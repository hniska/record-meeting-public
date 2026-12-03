import Foundation

/// The meeting language, and whether a finished recording is transcribed.
///
/// The language is chosen when the recording starts, not when it ends, so that
/// the live draft and the accurate transcription both use it. Before, the
/// question came at the end and the live tier had to guess from the previous
/// meeting.
///
/// Like `LivePreferences` this takes the store as an argument, so tests never
/// touch the real preferences.
public enum TranscriptionPreferences {
  /// The key predates this type. Keep it, so a user's last choice survives
  /// the move.
  private static let languageKey = "lastTranscriptionLanguage"
  private static let transcribeKey = "transcribeAfterRecording"

  /// The chosen language as an ISO code, or nil for auto-detect.
  public static func language(_ defaults: UserDefaults = .standard) -> String? {
    let stored = defaults.string(forKey: languageKey)
    return stored == "auto" ? nil : stored
  }

  /// Stores auto-detect as `"auto"` rather than removing the key. "The user
  /// picked auto" and "the user has never picked" read the same through
  /// `language()`, but they are different when deciding what to offer first.
  public static func setLanguage(_ code: String?, in defaults: UserDefaults = .standard) {
    defaults.set(code ?? "auto", forKey: languageKey)
  }

  /// Whether the user has chosen at all. Used to put their last choice first
  /// in the prompt.
  public static func hasChosenLanguage(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.string(forKey: languageKey) != nil
  }

  /// On unless switched off. The recording used to always ask at the end, so
  /// off by default would quietly stop transcribing for everyone who upgrades.
  public static func transcribesAfterRecording(_ defaults: UserDefaults = .standard) -> Bool {
    guard defaults.object(forKey: transcribeKey) != nil else { return true }
    return defaults.bool(forKey: transcribeKey)
  }

  public static func setTranscribesAfterRecording(
    _ enabled: Bool, in defaults: UserDefaults = .standard
  ) {
    defaults.set(enabled, forKey: transcribeKey)
  }
}
