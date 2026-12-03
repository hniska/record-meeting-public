import Foundation

/// The meeting languages the app offers, and the remembered choice.
///
/// A recording no longer asks for the language in a dialog. It uses the
/// choice remembered here, which the user changes in the menu (Recording
/// Options) or in Settings. The value lives under the key that
/// `TranscriptionPreferences` already used, so an existing user's choice
/// carries over; a user who never chose gets Auto-detect.
public enum MeetingLanguage: String, CaseIterable, Identifiable, Sendable {
  case swedish = "sv"
  case english = "en"
  case auto

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .swedish: return "Swedish"
    case .english: return "English"
    case .auto: return "Auto-detect"
    }
  }

  /// The ISO code sent to the transcribers, or nil for auto-detect.
  public var code: String? { self == .auto ? nil : rawValue }

  /// The remembered choice. No choice, or a value this build does not offer,
  /// reads as Auto-detect.
  public static func current(_ defaults: UserDefaults = .standard) -> MeetingLanguage {
    TranscriptionPreferences.language(defaults).flatMap(MeetingLanguage.init(rawValue:)) ?? .auto
  }

  public func save(in defaults: UserDefaults = .standard) {
    TranscriptionPreferences.setLanguage(code, in: defaults)
  }
}

/// The preferences one recording uses, read once when it starts.
///
/// A change in the menu or in Settings during a recording applies to the next
/// recording, not to this one: the live draft has already started in the
/// language it was given, and the transcription after Stop must agree with it.
public struct SessionPreferences: Equatable, Sendable {
  public var language: String?
  public var transcribeAfterRecording: Bool

  public init(language: String?, transcribeAfterRecording: Bool) {
    self.language = language
    self.transcribeAfterRecording = transcribeAfterRecording
  }

  public static func snapshot(_ defaults: UserDefaults = .standard) -> SessionPreferences {
    SessionPreferences(
      language: MeetingLanguage.current(defaults).code,
      transcribeAfterRecording: TranscriptionPreferences.transcribesAfterRecording(defaults))
  }
}
