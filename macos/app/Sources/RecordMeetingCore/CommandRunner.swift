import Foundation

/// What a finished child process left behind.
public struct CommandResult: Sendable {
  public let status: Int32
  public let stdout: String
  public let stderr: String

  public init(status: Int32, stdout: String, stderr: String) {
    self.status = status
    self.stdout = stdout
    self.stderr = stderr
  }
}

/// Runs an external command. Behind a protocol so `ClaudeCodeClient` can be
/// tested without spawning anything, the same way `AssemblyAIClient` takes an
/// injected `URLSession`.
public protocol CommandRunner: Sendable {
  /// `environment` of nil means inherit ours. That is what keeps the CLI
  /// logged in: a GUI app launched from Finder already carries the user
  /// environment its OAuth lookup needs.
  func run(
    executable: URL, arguments: [String], environment: [String: String]?,
    stdin: String, timeout: TimeInterval
  ) async throws -> CommandResult
}

/// The real one. Spawns the process, feeds it stdin, and collects both streams.
///
/// Three things here are load-bearing, because a meeting transcript is far
/// larger than the 64 KB pipe buffer in both directions:
///   - stdin is written on its own thread and closed, or a big prompt blocks
///     before the child has read any of it;
///   - stdout and stderr are drained on their own threads at the same time, or
///     the child blocks writing while we block waiting for it to exit;
///   - the drains use blocking `readDataToEndOfFile`, not a `readabilityHandler`.
///     A readability handler is re-armed after EOF and spins a core until it is
///     cleared, which is a livelock, not a slow path.
public struct ProcessCommandRunner: CommandRunner {
  public init() {}

  public func run(
    executable: URL, arguments: [String], environment: [String: String]?,
    stdin: String, timeout: TimeInterval
  ) async throws -> CommandResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    if let environment { process.environment = environment }

    let inPipe = Pipe()
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardInput = inPipe
    process.standardOutput = outPipe
    process.standardError = errPipe

    try process.run()

    let streams = DispatchGroup()
    let box = OutputBox()

    streams.enter()
    DispatchQueue.global(qos: .utility).async {
      box.setOut(outPipe.fileHandleForReading.readDataToEndOfFile())
      streams.leave()
    }
    streams.enter()
    DispatchQueue.global(qos: .utility).async {
      box.setErr(errPipe.fileHandleForReading.readDataToEndOfFile())
      streams.leave()
    }

    let stdinData = Data(stdin.utf8)
    DispatchQueue.global(qos: .utility).async {
      if !stdinData.isEmpty {
        try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
      }
      try? inPipe.fileHandleForWriting.close()
    }

    // A hung child is killed rather than waited on forever. Terminating it
    // closes its pipes, so the drains above finish too.
    let timedOut = Flag()
    let killer = DispatchWorkItem {
      if process.isRunning {
        timedOut.set()
        process.terminate()
      }
    }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)

    await withTaskCancellationHandler {
      await Self.waitForExit(process)
    } onCancel: {
      process.terminate()
    }
    killer.cancel()

    await Self.waitForStreams(streams)

    if timedOut.isSet {
      throw NSError(
        domain: "ClaudeCode", code: -3,
        userInfo: [
          NSLocalizedDescriptionKey:
            "\(executable.lastPathComponent) did not finish within \(Int(timeout))s."
        ])
    }
    if Task.isCancelled { throw CancellationError() }

    return CommandResult(
      status: process.terminationStatus,
      stdout: String(decoding: box.out, as: UTF8.self),
      stderr: String(decoding: box.err, as: UTF8.self))
  }

  /// Called exactly once per process, off the cooperative pool so a blocking
  /// `waitUntilExit` cannot starve a Swift concurrency thread.
  private static func waitForExit(_ process: Process) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      DispatchQueue.global(qos: .utility).async {
        process.waitUntilExit()
        continuation.resume()
      }
    }
  }

  private static func waitForStreams(_ group: DispatchGroup) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      group.notify(queue: DispatchQueue.global(qos: .utility)) { continuation.resume() }
    }
  }
}

/// Holds the two drained streams. Written once per stream from a reader
/// thread, read after `DispatchGroup.notify`, so the lock is belt and braces.
private final class OutputBox: @unchecked Sendable {
  private var outData = Data()
  private var errData = Data()
  private var lock = os_unfair_lock_s()

  func setOut(_ data: Data) {
    os_unfair_lock_lock(&lock); outData = data; os_unfair_lock_unlock(&lock)
  }

  func setErr(_ data: Data) {
    os_unfair_lock_lock(&lock); errData = data; os_unfair_lock_unlock(&lock)
  }

  var out: Data {
    os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
    return outData
  }

  var err: Data {
    os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
    return errData
  }
}

/// A one-way flag set from a timer thread and read after the process exits.
private final class Flag: @unchecked Sendable {
  private var value = false
  private var lock = os_unfair_lock_s()

  func set() {
    os_unfair_lock_lock(&lock); value = true; os_unfair_lock_unlock(&lock)
  }

  var isSet: Bool {
    os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
    return value
  }
}
