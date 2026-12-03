import Foundation

/// One recording is many files: the audio, the accurate transcript, the live
/// draft, and the notes. Deleting a recording means deleting all of them, so
/// they have to be found as a set.
///
/// The set is read from the folder rather than built from `URLPaths`, because
/// a recording can carry files no current code writes — `.summary.md` from an
/// earlier version, for one. Anything named after the recording belongs to it.
public enum RecordingFiles {
  /// Inner extensions that name a companion file rather than the recording.
  private static let companionKinds: Set<String> = URL.companionKinds.union(["summary"])

  /// Every file that belongs to the recording `url` is part of, newest name
  /// order. Works from any of them — the audio, a transcript or the notes.
  /// Returns an empty array when the folder cannot be read.
  public static func all(for url: URL) -> [URL] {
    let directory = url.deletingLastPathComponent()
    let stem = stem(of: url)
    guard !stem.isEmpty else { return [] }
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else { return [] }

    // The trailing dot is what keeps `meeting_a` from matching `meeting_ab`.
    return entries
      .filter { $0.lastPathComponent.hasPrefix(stem + ".") }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// The recording's base name: `meeting_x.m4a`, `meeting_x.diarized.txt` and
  /// `meeting_x.notes.md` all give `meeting_x`.
  private static func stem(of url: URL) -> String {
    var base = url.deletingPathExtension()
    if companionKinds.contains(base.pathExtension) {
      base = base.deletingPathExtension()
    }
    return base.lastPathComponent
  }
}
