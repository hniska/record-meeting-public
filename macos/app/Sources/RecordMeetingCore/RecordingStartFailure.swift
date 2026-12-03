import Foundation

/// What the user is told when a recording could not start.
///
/// A start often comes from the global shortcut, with no window and no open
/// menu, so an error that only the menu shows is an error nobody sees: the
/// user believes the meeting is being recorded.
///
/// Built from the error itself, so the classes here must follow the real
/// throw sites: `MicrophoneCapture`, `SystemAudioCapture` and audiotee.
public struct RecordingStartFailure: Equatable, Sendable {
  /// The System Settings page that can solve the problem.
  public enum PrivacyPage: Equatable, Sendable {
    case microphone, systemAudio

    public var url: URL {
      let anchor: String
      switch self {
      case .microphone: anchor = "Privacy_Microphone"
      case .systemAudio: anchor = "Privacy_ScreenCapture"
      }
      return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
  }

  public let headline = "Recording did not start"
  public let reason: String
  /// Nil when no permission can solve this problem.
  public let privacyPage: PrivacyPage?
  /// As long as a problem after Stop stays on the panel.
  public let autoCloseDelay: TimeInterval = 30

  public init(error: Error) {
    let error = error as NSError
    switch Self.source(domain: error.domain, code: error.code) {
    case .microphone?:
      privacyPage = .microphone
      reason = "RecordMeeting could not use the microphone. Check that it has access."
    case .systemAudio?:
      privacyPage = .systemAudio
      reason = "RecordMeeting could not capture the sound from other apps. Check that it has access."
    case nil:
      privacyPage = nil
      let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
      reason = text.isEmpty ? "An unknown problem occurred." : text
    }
  }

  private static func source(domain: String, code: Int) -> PrivacyPage? {
    switch domain {
    case "RecordMeeting":
      // 1 is `SystemAudioCapture`, 4 is `MicrophoneCapture`. 2 and 3 are an
      // audio format and a file, which no permission can solve.
      switch code {
      case 1: return .systemAudio
      case 4: return .microphone
      default: return nil
      }
    case "com.apple.coreaudio.avfaudio":
      // `AVAudioEngine.start()` in `MicrophoneCapture`.
      return .microphone
    default:
      // A Swift error bridges to the domain "<Module>.<Type>".
      return domain.hasSuffix(".AudioTeeError") ? .systemAudio : nil
    }
  }
}
