import Foundation

/// What the audio player must do after a user action.
public enum PlaybackCommand: Equatable, Sendable {
  case play(from: TimeInterval)
  case resume
  case pause
}

/// The rules of the meeting player, without the player.
///
/// Every way to start audio goes through this one state: a transcript line, a
/// timestamp in the notes, a highlight and the play button. The audio therefore
/// always has a visible state and the play button can always stop it.
public struct PlaybackState: Equatable, Sendable {
  public private(set) var isPlaying = false
  /// The time of the line or timestamp that started the audio, or nil when
  /// the audio is not at such a point.
  public private(set) var startedFrom: TimeInterval?
  /// Zero until the audio file is open.
  public var duration: TimeInterval

  public init(duration: TimeInterval = 0) {
    self.duration = duration
  }

  /// A time inside the recording. While the length is not known (zero), only
  /// the start is limited.
  public static func clamp(_ seconds: TimeInterval, duration: TimeInterval) -> TimeInterval {
    let positive = max(seconds, 0)
    return duration > 0 ? min(positive, duration) : positive
  }

  /// A click on a transcript line: the line that plays pauses, any other line
  /// starts.
  public mutating func toggleLine(at seconds: TimeInterval) -> PlaybackCommand {
    if isPlaying, startedFrom == seconds {
      isPlaying = false
      startedFrom = nil
      return .pause
    }
    return seek(to: seconds)
  }

  /// A timestamp in the notes or a highlight: always plays from that point.
  public mutating func seek(to seconds: TimeInterval) -> PlaybackCommand {
    isPlaying = true
    startedFrom = seconds
    return .play(from: Self.clamp(seconds, duration: duration))
  }

  /// The play button or the Space key.
  public mutating func togglePlay() -> PlaybackCommand {
    isPlaying.toggle()
    if isPlaying { return .resume }
    startedFrom = nil
    return .pause
  }

  /// The user moved the scrubber. Audio that plays continues to play.
  public mutating func scrubbed() {
    startedFrom = nil
  }

  /// The audio reached its end, or could not start.
  public mutating func finished() {
    isPlaying = false
    startedFrom = nil
  }

  public mutating func stop() {
    finished()
  }
}

/// Who gets the Space key in a meeting that has a player.
public enum SpaceKeyRule {
  public enum Focus: Sendable {
    /// A text field: Space is a character.
    case editableText
    /// A button, a pop-up or a segmented control: Space operates it.
    case control
    /// Anything else, such as selectable transcript text.
    case other
  }

  /// A window gives focus to its first control when it opens. That focus is
  /// not a choice of the user, so it must not take Space from the player. The
  /// user chooses a control with Tab, and then Space operates that control.
  public static func playerTakesSpace(focus: Focus, focusCameFromTab: Bool) -> Bool {
    switch focus {
    case .editableText: return false
    case .control: return !focusCameFromTab
    case .other: return true
    }
  }
}
