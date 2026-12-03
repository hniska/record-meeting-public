import Foundation

/// What the floating panel says about a meeting after Stop.
public enum SavedMeetingPhase: Equatable, Sendable {
  case saving
  case audioSaved
  case transcribing
  case transcriptReady
  case needsAttention

  public var title: String {
    switch self {
    case .saving: return "Saving the audio…"
    case .audioSaved: return "Audio saved"
    case .transcribing: return "Audio saved. Transcribing…"
    case .transcriptReady: return "Transcript ready"
    case .needsAttention: return "Audio saved. Needs attention."
    }
  }
}

/// Something that occurred to a stopped meeting.
public enum SavedMeetingEvent: Equatable, Sendable {
  /// The recorder returned the finished file.
  case audioSaved(expectsTranscript: Bool)
  case transcriptionStarted
  case transcriptReady
  case transcriptionCancelled
  /// The transcription failed or did not start.
  case problem
}

/// The state of one stopped meeting, for the floating panel.
///
/// It belongs to one audio URL for its full life. An event for a different
/// URL does nothing, so a result from another meeting cannot show here.
public struct SavedMeetingProgress: Equatable, Sendable {
  public let meeting: URL
  public private(set) var phase: SavedMeetingPhase = .saving
  /// True when the audio is saved and no transcript will follow.
  private var endsAtAudioSaved = false

  public init(meeting: URL) {
    self.meeting = meeting
  }

  /// True when no more work is running for this meeting.
  public var isFinal: Bool {
    switch phase {
    case .saving, .transcribing: return false
    case .audioSaved: return endsAtAudioSaved
    case .transcriptReady, .needsAttention: return true
    }
  }

  /// Seconds before the panel closes by itself. Nil while work is running. A
  /// problem stays longer, because the user must act on it.
  public var autoCloseDelay: TimeInterval? {
    guard isFinal else { return nil }
    return phase == .needsAttention ? 30 : 10
  }

  public mutating func apply(_ event: SavedMeetingEvent, for url: URL) {
    guard url == meeting else { return }
    switch event {
    case .audioSaved(let expectsTranscript):
      guard phase == .saving else { return }
      phase = .audioSaved
      endsAtAudioSaved = !expectsTranscript
    case .transcriptionStarted:
      guard phase != .saving else { return }
      phase = .transcribing
      endsAtAudioSaved = false
    case .transcriptReady:
      guard phase == .transcribing else { return }
      phase = .transcriptReady
    case .transcriptionCancelled:
      guard phase == .transcribing else { return }
      phase = .audioSaved
      endsAtAudioSaved = true
    case .problem:
      guard phase == .audioSaved || phase == .transcribing else { return }
      phase = .needsAttention
    }
  }
}
