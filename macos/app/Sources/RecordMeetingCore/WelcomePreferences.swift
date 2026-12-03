import Foundation

/// Whether to show the welcome window, which points to the menu bar icon.
///
/// RecordMeeting has no Dock icon and no main window, so a new user who starts
/// it sees nothing happen and can think it failed. The welcome window shows
/// where the icon is. It appears once, on the first launch, and again only
/// when the user asks for it (opening the running app, or Help).
public enum WelcomePreferences {
  private static let seenKey = "hasSeenWelcome"

  /// Call once per launch. True for a new user on the first launch. A user
  /// with recordings already found the app, so an upgrade never shows it.
  /// Either way the answer is stored, so it is never shown by itself again.
  public static func decideAtLaunch(_ defaults: UserDefaults = .standard, hasRecordings: Bool) -> Bool {
    guard !defaults.bool(forKey: seenKey) else { return false }
    defaults.set(true, forKey: seenKey)
    return !hasRecordings
  }
}
