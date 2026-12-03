import Foundation

/// Whether the live draft is cleaned up by the on-device model while
/// recording. Mirrors `LivePreferences`: takes the store as an argument so
/// tests can pass their own suite instead of writing to the real
/// preferences.
public enum LiveCleanupPreferences {
  private static let enabledKey = "liveCleanupEnabled"

  public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: enabledKey)
  }

  public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
    defaults.set(enabled, forKey: enabledKey)
  }

  /// Removes the key rather than storing `false`, so a later change of
  /// default reaches users who never chose.
  public static func reset(_ defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: enabledKey)
  }
}
