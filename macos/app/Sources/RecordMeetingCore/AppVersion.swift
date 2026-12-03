import Foundation

/// The text that tells a person which version of the app is installed.
///
/// The version comes from `Info.plist`. `build.sh` writes the build number
/// into the app bundle, so each build of new code has a higher number.
public enum AppVersion {
  public static var installed: String {
    display(info: Bundle.main.infoDictionary)
  }

  /// "Version 0.1.0 (212)". With no version, the code does not run from a
  /// built app (for example `swift run`).
  public static func display(info: [String: Any]?) -> String {
    guard let version = text(info?["CFBundleShortVersionString"]) else {
      return "Development build"
    }
    guard let build = text(info?["CFBundleVersion"]) else {
      return "Version \(version)"
    }
    return "Version \(version) (\(build))"
  }

  private static func text(_ value: Any?) -> String? {
    guard let string = value as? String else { return nil }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
