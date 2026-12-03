import Foundation

/// The recordings on disk, newest first.
///
/// Every call reads the folder. That matters: the menu shows this list, and a
/// menu that reads it once keeps showing the state of the folder at the moment
/// it was first built, so recordings made later never appear. Reading a
/// directory of a few dozen entries is cheap, and the menu is built rarely by
/// design (see the menu-rebuild rule in CLAUDE.md).
///
/// The directory is an argument rather than the home folder, so this is
/// testable.
public enum RecentRecordings {
  private static let audioExtensions: Set<String> = ["m4a", "mp3"]

  public static func list(in directory: URL, max: Int = 10) -> [URL] {
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return [] }

    let audio = entries.filter { audioExtensions.contains($0.pathExtension.lowercased()) }
    let sorted = audio.sorted { a, b in
      modified(a) > modified(b)
    }
    return Array(sorted.prefix(max))
  }

  private static func modified(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
      ?? .distantPast
  }
}
