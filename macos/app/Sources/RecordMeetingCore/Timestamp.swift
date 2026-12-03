import Foundation

public enum Timestamp {
  /// "HH:MM:SS" -> seconds. Returns nil for malformed input.
  public static func seconds(from string: String) -> Double? {
    let parts = string.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    guard let hours = Int(parts[0]), let minutes = Int(parts[1]), let secs = Int(parts[2]) else {
      return nil
    }
    guard hours >= 0, (0...59).contains(minutes), (0...59).contains(secs) else { return nil }
    return Double(hours * 3600 + minutes * 60 + secs)
  }

  /// seconds -> "HH:MM:SS". Negative input clamps to zero; fractions are
  /// dropped so the value round-trips through `seconds(from:)`.
  public static func string(from seconds: Double) -> String {
    let total = Int(max(0, seconds.rounded(.down)))
    return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
  }
}
