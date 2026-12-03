import Foundation

/// How many speakers of a transcript have a real name.
public struct SpeakerNamingProgress: Equatable, Sendable {
  public let named: Int
  public let total: Int

  /// "2 of 4 speakers named", or nil when there is nothing left to name.
  public var summary: String? {
    guard total > 0, named < total else { return nil }
    return "\(named) of \(total) speakers named"
  }
}

public enum SpeakerNaming {
  private static let unnamedPrefix = "SPEAKER_"

  /// True for the labels AssemblyAI gives: `SPEAKER_A`, `SPEAKER_12`.
  public static func isUnnamed(_ label: String) -> Bool {
    guard label.hasPrefix(unnamedPrefix) else { return false }
    let suffix = label.dropFirst(unnamedPrefix.count)
    return !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
  }

  public static func progress(labels: [String]) -> SpeakerNamingProgress {
    SpeakerNamingProgress(
      named: labels.filter { !isUnnamed($0) }.count, total: labels.count)
  }
}
