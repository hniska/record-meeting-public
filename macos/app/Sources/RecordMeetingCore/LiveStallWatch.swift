import Foundation

/// Tells a dead transcription engine from a paused recording.
///
/// The live engine catches its own inference errors and carries on, so a total
/// failure never arrives as a thrown error. The only sign is that text stops
/// arriving. Silence alone is not enough evidence, though: a paused recording
/// writes no frames on purpose, so the engine is fed nothing and answers
/// nothing. Reading that as a failure stopped the tier for good, and the draft
/// stayed dead for the rest of the meeting because `LiveSession.append` drops
/// audio once the session has failed.
///
/// So the decision needs both clocks. Text counts as missing only while audio
/// is still flowing, and the first audio after a gap restarts the text clock,
/// which gives the engine the full limit again on resume instead of failing it
/// for a silence it was never awake for.
public struct LiveStallWatch {
  /// How long the engine may go without text while audio keeps arriving.
  private let silenceLimit: TimeInterval
  /// A gap in the audio this long means the recording is paused, or the
  /// capture graph is down. Either way the engine is not to blame.
  private let idleGap: TimeInterval

  private var lastAudio: Date?
  private var lastText: Date?

  /// - Parameters:
  ///   - silenceLimit: seconds without text before the engine counts as dead.
  ///   - idleGap: seconds without audio that mean the engine is idle, not stalled.
  public init(silenceLimit: TimeInterval = 30, idleGap: TimeInterval = 2) {
    self.silenceLimit = max(0, silenceLimit)
    self.idleGap = max(0, idleGap)
  }

  /// Forget everything. Call when a recording starts or stops.
  public mutating func reset() {
    lastAudio = nil
    lastText = nil
  }

  /// Report that audio reached the engine.
  public mutating func sawAudio(at now: Date = Date()) {
    // Coming back from a pause: the engine owes text from now, not from
    // before the gap.
    if let previous = lastAudio, now.timeIntervalSince(previous) > idleGap, lastText != nil {
      lastText = now
    }
    lastAudio = now
  }

  /// Report that the engine produced text.
  public mutating func sawText(at now: Date = Date()) {
    lastText = now
  }

  /// Whether the engine has gone quiet while being fed.
  ///
  /// False until the first text: a model still loading its first window has
  /// nothing to answer with yet.
  public func isStalled(at now: Date = Date()) -> Bool {
    guard let lastText, let lastAudio else { return false }
    guard now.timeIntervalSince(lastAudio) <= idleGap else { return false }
    return now.timeIntervalSince(lastText) > silenceLimit
  }
}
