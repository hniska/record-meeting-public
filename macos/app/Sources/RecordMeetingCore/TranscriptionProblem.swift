import Foundation

/// What a transcription problem means for the banner in the meeting window.
///
/// `AppState` keeps a problem as one sentence, because a problem is also shown
/// as text. This type reads that sentence, so the rule is in one tested place.
public struct TranscriptionProblem: Equatable, Sendable {
  /// What succeeded, then what failed.
  public let headline: String
  /// True when a retry cannot work until the user corrects the API key.
  public let needsKeySetup: Bool

  public init(message: String, transcriptKept: Bool = false) {
    let failed = message.hasPrefix("Transcription failed")
    if transcriptKept {
      // A redo: the audio was never in doubt, the transcript is what the
      // reader wants to know about. The client writes only a complete result.
      headline = failed
        ? "Transcription failed. The current transcript is kept."
        : "Transcription not started. The current transcript is kept."
    } else {
      headline = failed
        ? "Audio saved. Transcription failed."
        : "Audio saved. Transcription not started."
    }
    needsKeySetup = message.localizedCaseInsensitiveContains("AssemblyAI key")
      || message.range(of: #"\bHTTP 401\b"#, options: .regularExpression) != nil
  }
}
