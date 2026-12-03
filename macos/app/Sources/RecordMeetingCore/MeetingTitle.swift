import Foundation

/// A title the user gave a meeting. It is stored beside the audio as
/// `meeting_x.title.txt`, so the audio URL stays the meeting's identity and
/// `RecordingFiles.all(for:)` moves the title to the Trash with the meeting.
public enum MeetingTitle {
  public static let maximumLength = 120

  /// One line, no spaces at the ends, not longer than the limit.
  public static func normalized(_ text: String) -> String {
    let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
    return String(words.joined(separator: " ").prefix(maximumLength))
  }

  /// Nil when the meeting has no title, or when the file holds only spaces.
  public static func read(for audioURL: URL) -> String? {
    guard let text = try? String(contentsOf: audioURL.titleURL, encoding: .utf8) else { return nil }
    let title = normalized(text)
    return title.isEmpty ? nil : title
  }

  /// An empty title removes the file, and the date is the title again.
  public static func save(_ text: String, for audioURL: URL) throws {
    let title = normalized(text)
    let url = audioURL.titleURL
    if title.isEmpty {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
      return
    }
    try title.write(to: url, atomically: true, encoding: .utf8)
  }
}
