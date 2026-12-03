import Foundation

/// How a speaker label from a transcript file looks on the screen. The file
/// format (`[SPEAKER_A]`) does not change, and a rename still uses the label
/// from the file.
public enum SpeakerDisplay {
  private static let prefix = "SPEAKER_"

  /// True for a label that AssemblyAI gave, and not a name that a person gave.
  public static func isPlaceholder(_ label: String) -> Bool {
    guard label.hasPrefix(prefix), label.count > prefix.count else { return false }
    return label.dropFirst(prefix.count).allSatisfy { $0.isUppercase || $0.isNumber }
  }

  /// "SPEAKER_A" gives "Speaker A", and the draft's "YOU" and "OTHERS" read
  /// as in the live view. Any other label does not change.
  public static func name(_ label: String) -> String {
    switch label {
    case "YOU": return "You"
    case "OTHERS": return "Others"
    default: return isPlaceholder(label) ? "Speaker \(label.dropFirst(prefix.count))" : label
    }
  }

  /// One palette position per speaker, in the order the speakers first talk.
  /// A rename keeps the order, so a speaker keeps the color.
  public static func colorIndices(labels: [String], paletteSize: Int) -> [String: Int] {
    guard paletteSize > 0 else { return [:] }
    var indices: [String: Int] = [:]
    var seen = 0
    for label in labels where indices[label] == nil {
      indices[label] = seen % paletteSize
      seen += 1
    }
    return indices
  }

  /// One value per line: true when the line starts a run of one speaker, and
  /// so shows the label.
  public static func runStarts(_ labels: [String]) -> [Bool] {
    labels.indices.map { $0 == 0 || labels[$0] != labels[$0 - 1] }
  }
}
