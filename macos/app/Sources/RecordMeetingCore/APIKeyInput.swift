import Foundation

public enum APIKeyInput {
  /// A key copied from a web page often has a space or a newline at an end.
  /// The key itself never does, so remove them before the key is stored.
  public static func cleaned(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
