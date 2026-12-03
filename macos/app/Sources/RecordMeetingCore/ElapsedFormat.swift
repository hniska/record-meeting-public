import Foundation

/// Formats an elapsed-time interval for display.
public enum ElapsedFormat {
  /// "MM:SS" under an hour, "H:MM:SS" at or above. Negative values clamp to "00:00".
  public static func string(from seconds: TimeInterval) -> String {
    let secs = max(0, Int(seconds))
    let hours = secs / 3600
    let minutes = (secs % 3600) / 60
    let remainingSecs = secs % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, remainingSecs)
    }
    return String(format: "%02d:%02d", minutes, remainingSecs)
  }
}
