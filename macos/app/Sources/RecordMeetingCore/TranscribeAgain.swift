import Foundation

/// A meeting that already has a final transcript can be transcribed again, for
/// example when it was made in the wrong language.
public enum TranscribeAgain {
  /// With no transcript, Create Transcript or Retry is the action. During a
  /// recording or a transcription, the audio or the transcript is still in use.
  public static func isOffered(status: MeetingStatus, hasTranscript: Bool) -> Bool {
    guard hasTranscript else { return false }
    switch status {
    case .recording, .paused, .transcribing: return false
    case .transcriptReady, .audioSaved, .needsAttention: return true
    }
  }

  /// What the question says before anything happens. `AssemblyAIClient` writes
  /// the transcript only after a complete result, so a failed or cancelled run
  /// leaves the current file as it was.
  public static func message(writesNotes: Bool, hasNotes: Bool) -> String {
    var text = "The audio file is sent to AssemblyAI again. The new transcript replaces the "
      + "current one, and any speaker names you added to it are lost. "
      + "If the transcription fails, the current transcript is kept."
    if writesNotes {
      text += hasNotes
        ? " The meeting notes are replaced with new notes from the new transcript."
        : " Meeting notes are written from the new transcript."
    } else if hasNotes {
      text += " The current meeting notes do not change."
    }
    return text
  }

  /// True when work on the meeting that `file` belongs to has just ended, so a
  /// view that shows the file must read it again. `was` and `is` are the values
  /// before and after a change of `transcribingURL` or `summarizingURL`.
  public static func workFinished(for file: URL, was old: URL?, is new: URL?) -> Bool {
    guard new == nil, let old else { return false }
    return old.isSameRecording(as: file)
  }
}

/// The first line of the recording panel. The language is there because a
/// recording no longer asks for it, and a wrong one gives a bad transcript.
public enum RecordingPanelTitle {
  public static func text(isPaused: Bool, language: String) -> String {
    "\(isPaused ? "Paused" : "Recording") · \(language)"
  }
}

extension SessionPreferences {
  /// The name of the language this recording uses.
  public var languageTitle: String {
    guard let language else { return MeetingLanguage.auto.title }
    return MeetingLanguage(rawValue: language)?.title ?? language
  }
}
