import Foundation

/// Applies the decision map on top of a raw `LiveTranscript`, without ever
/// mutating the draft itself. The panel, the reader window and
/// `writeLiveDraft` all render through `apply`; the raw draft stays the
/// source of truth.
public enum CleanupOverlay {
  /// Substitutes a segment's text only when a `.cleaned` decision exists for
  /// its key *and* that decision's `from` still equals the segment's current
  /// text. That second check is what makes a stale or colliding key safe: a
  /// re-decoded window mints a new key and is never touched by an old
  /// decision, and two segments that happen to share a key (see
  /// `CleanupKey`) are still told apart by their own text. Speaker, time and
  /// `isConfirmed` are untouched either way.
  public static func apply(
    _ decisions: [CleanupKey: CleanupDecision], to transcript: LiveTranscript
  ) -> LiveTranscript {
    let segments = transcript.segments.map { segment -> LiveSegment in
      let key = CleanupKey(startSeconds: segment.startSeconds, speaker: segment.speaker)
      guard let decision = decisions[key], case .cleaned(let text, let from) = decision,
        from == segment.text
      else { return segment }
      var cleaned = segment
      cleaned.text = text
      return cleaned
    }
    return LiveTranscript(segments: segments)
  }

  /// Drops decisions whose key matches no current segment, so the map cannot
  /// grow without bound across a long recording.
  public static func prune(
    _ decisions: [CleanupKey: CleanupDecision], against segments: [LiveSegment]
  ) -> [CleanupKey: CleanupDecision] {
    let liveKeys = Set(
      segments.map { CleanupKey(startSeconds: $0.startSeconds, speaker: $0.speaker) })
    return decisions.filter { liveKeys.contains($0.key) }
  }
}
