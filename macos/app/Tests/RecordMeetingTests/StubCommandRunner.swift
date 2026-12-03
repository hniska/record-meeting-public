import Foundation
import RecordMeetingCore

/// CommandRunner stub for driving ClaudeCodeClient in tests without spawning
/// anything. Set `handler` to map an invocation to a canned result; every call
/// is recorded so a test can assert on argv, stdin, and the environment.
final class StubCommandRunner: CommandRunner, @unchecked Sendable {
  struct Invocation {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]?
    let stdin: String
    let timeout: TimeInterval
  }

  var handler: ((Invocation) throws -> CommandResult)?
  private(set) var invocations: [Invocation] = []

  var lastArguments: [String] { invocations.last?.arguments ?? [] }
  var lastStdin: String { invocations.last?.stdin ?? "" }

  func run(
    executable: URL, arguments: [String], environment: [String: String]?,
    stdin: String, timeout: TimeInterval
  ) async throws -> CommandResult {
    let invocation = Invocation(
      executable: executable, arguments: arguments, environment: environment,
      stdin: stdin, timeout: timeout)
    invocations.append(invocation)
    guard let handler else { return CommandResult(status: 0, stdout: "", stderr: "") }
    return try handler(invocation)
  }
}
