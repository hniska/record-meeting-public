import Foundation

/// Identifies one live-draft segment for the cleanup overlay. `startSeconds`
/// alone is not unique: `WindowAccumulator.ordered()` resolves ties by
/// speaker, so two segments can share a timestamp, and `promoteTail` appends
/// at `nextWindowStart`, which a window may already occupy. Identity is still
/// best-effort even with the pair - a re-decode that shifts the first token
/// timing mints a new key rather than rewriting the old one - but the overlay
/// only ever substitutes when the stored raw text also matches, so a stale or
/// colliding key never shows wrong text, only a wasted cleanup.
public struct CleanupKey: Hashable, Sendable {
  public let startSeconds: Double
  public let speaker: LiveSpeaker

  public init(startSeconds: Double, speaker: LiveSpeaker) {
    self.startSeconds = startSeconds
    self.speaker = speaker
  }
}

/// What the model did with one line, and the raw text that decision was made
/// from. Keeping `from` alongside the outcome is what lets a later reader
/// tell a stale decision from a current one, without a separate lookup.
public enum CleanupDecision: Equatable, Sendable {
  /// Accepted by `CleanupGuard`.
  case cleaned(text: String, from: String)
  /// Refused by the model, rejected by the guard, or given up on after
  /// `CleanupPlan.maxAttempts` - greedy decoding is deterministic, so a
  /// rejection is final and is never retried.
  case rejected(from: String)

  /// The raw text this decision was made from, whichever case it is.
  public var from: String {
    switch self {
    case .cleaned(_, let from): return from
    case .rejected(let from): return from
    }
  }
}
