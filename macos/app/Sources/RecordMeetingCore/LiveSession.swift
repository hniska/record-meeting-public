import Foundation

/// The transcription back end, behind a protocol so the coordinator can be
/// tested without Core ML, and so a deliberately failing back end can prove
/// the isolation rule.
public protocol LiveTranscribing: AnyObject {
  /// Loads models and opens the stream. Throwing here must not stop a recording.
  func start() async throws
  /// Hands over audio. Never throws: the engine swallows its own errors.
  func append(_ chunk: LiveAudioChunk)
  /// Closes the stream and returns any text no window covered.
  func finish() async -> String
}

/// Owns the live tier and contains its failures.
///
/// Nothing here is allowed to propagate an error to the recording path. A
/// back end that cannot start leaves the session `.failed` and the caller
/// carries on. This holds for recoverable errors and for a slow back end.
/// It cannot hold for an out-of-memory condition or a crash inside Core ML,
/// because the model runs in this process — that would need a helper
/// process, which is not part of this change.
public final class LiveSession {
  private let transcriber: LiveTranscribing

  public private(set) var status: LiveStatus = .off
  public private(set) var transcript = LiveTranscript()

  public init(transcriber: LiveTranscribing) {
    self.transcriber = transcriber
  }

  public var isRunning: Bool {
    if case .running = status { return true }
    return false
  }

  public func start() async {
    do {
      try await transcriber.start()
      status = .running
    } catch {
      status = .failed(error.localizedDescription)
    }
  }

  public func append(_ chunk: LiveAudioChunk) {
    guard isRunning else { return }
    transcriber.append(chunk)
  }

  public func update(_ transcript: LiveTranscript) {
    self.transcript = transcript
  }

  /// Marks the tier stopped. Used when the audio queue overflows, which means
  /// the engine has fallen behind real time and its timestamps can no longer
  /// be trusted against the audio file.
  public func fail(_ reason: String) {
    status = .failed(reason)
  }

  public func markDegraded() {
    guard isRunning else { return }
    status = .degraded
  }

  /// Returns the closing text, or nothing if the tier never ran.
  public func finish() async -> String {
    guard isRunning || status == .degraded else { return "" }
    let tail = await transcriber.finish()
    status = .off
    return tail
  }
}
