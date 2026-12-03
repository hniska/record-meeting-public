import Foundation

/// Who spoke, as far as the two capture channels can tell.
/// The microphone is you; the system-audio tap is everybody else.
public enum LiveSpeaker: String, Equatable, Sendable {
  case you = "YOU"
  case others = "OTHERS"
}

/// One piece of live draft text, placed on the recording's own timeline.
public struct LiveSegment: Equatable, Sendable {
  public var speaker: LiveSpeaker
  public var startSeconds: Double
  public var text: String
  /// Whether the engine considered this window settled. Display hint only —
  /// it is not a state machine, see `WindowAccumulator`.
  public var isConfirmed: Bool

  public init(speaker: LiveSpeaker, startSeconds: Double, text: String, isConfirmed: Bool) {
    self.speaker = speaker
    self.startSeconds = startSeconds
    self.text = text
    self.isConfirmed = isConfirmed
  }
}

/// The draft transcript as shown in the panel and written to `.live.txt`.
public struct LiveTranscript: Equatable, Sendable {
  public var segments: [LiveSegment]

  public init(segments: [LiveSegment] = []) {
    self.segments = segments
  }

  /// The newest `count` segments, oldest first — what the floating panel shows.
  public func recent(_ count: Int) -> [LiveSegment] {
    guard count > 0, segments.count > count else { return segments }
    return Array(segments.suffix(count))
  }

  /// `[YOU] HH:MM:SS  text` lines, the same shape `TranscriptParser` already
  /// reads. Returns an empty string when there is nothing, so the caller can
  /// skip writing a file rather than leave an empty one behind.
  public func fileText() -> String {
    let lines = segments.compactMap { seg -> String? in
      let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      return "[\(seg.speaker.rawValue)] \(Timestamp.string(from: seg.startSeconds))  \(text)"
    }
    guard !lines.isEmpty else { return "" }
    return lines.joined(separator: "\n") + "\n"
  }
}

/// How the live tier is doing. `.failed` never means the recording failed.
public enum LiveStatus: Equatable, Sendable {
  case off
  case loadingModel(Double)
  case running
  /// Audio is flowing and there is speech, but no text has arrived for a
  /// while. The engine swallows its own errors, so this is how we notice.
  case degraded
  case failed(String)

  public var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }
}
