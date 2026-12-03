import Foundation

/// Works out what to send on the next cleanup tick. Pure, like
/// `SegmentWindow`/`LiveTierSwitch`: the next batch is recomputed from the
/// decision map on every tick rather than held behind a marker, so there is
/// no marker to corrupt if a tick fails.
public enum CleanupPlan {
  /// After this many attempts with no decision recorded (a refused or
  /// miscounted batch, every time), a key is given up on rather than retried
  /// on every tick for the rest of the meeting.
  public static let maxAttempts = 3

  public struct Batch: Equatable, Sendable {
    public var keys: [CleanupKey]
    public var lines: [String]

    public init(keys: [CleanupKey], lines: [String]) {
      self.keys = keys
      self.lines = lines
    }
  }

  /// Nil means there is nothing worth sending this tick.
  ///
  /// Confirmed, non-empty segments only. The newest one is held back unless
  /// `includeNewest` (set by the final pass over the held-back tail, since
  /// there is nothing newer coming to settle it) - it is still likely to be
  /// rewritten by the engine before the meeting moves on. A key already
  /// decided for its *current* text is done; a key whose stored raw text no
  /// longer matches (the segment was rewritten) is sent again; a key with no
  /// decision at the attempt limit is skipped rather than retried forever.
  public static func next(
    in segments: [LiveSegment],
    decisions: [CleanupKey: CleanupDecision],
    attempts: [CleanupKey: Int],
    includeNewest: Bool = false,
    maxLines: Int = 3,
    maxCharacters: Int = 600
  ) -> Batch? {
    var candidates = segments.filter {
      $0.isConfirmed && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    if !includeNewest, !candidates.isEmpty {
      candidates.removeLast()
    }

    var keys: [CleanupKey] = []
    var lines: [String] = []
    var characters = 0

    for segment in candidates {
      let key = CleanupKey(startSeconds: segment.startSeconds, speaker: segment.speaker)
      if let decision = decisions[key], decision.from == segment.text {
        continue
      }
      if decisions[key] == nil, (attempts[key] ?? 0) >= maxAttempts {
        continue
      }
      guard keys.count < maxLines else { break }
      // Always take at least one line even if it alone exceeds the cap, so a
      // single long segment cannot stall cleanup entirely.
      guard characters + segment.text.count <= maxCharacters || keys.isEmpty else { break }

      keys.append(key)
      lines.append(segment.text)
      characters += segment.text.count
    }

    guard !keys.isEmpty else { return nil }
    return Batch(keys: keys, lines: lines)
  }
}
