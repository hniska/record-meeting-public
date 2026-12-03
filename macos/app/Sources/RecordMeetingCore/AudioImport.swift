import Foundation

/// What to do with one imported audio file.
public struct AudioImportPlan: Equatable, Sendable {
  /// The audio URL of the meeting: its identity from now on.
  public let destination: URL
  public let needsCopy: Bool
  /// Nil for a file that is already a meeting: it keeps the title it has.
  public let title: String?
}

/// Makes an imported file a normal meeting.
///
/// The list reads only the recordings folder. A file left somewhere else got a
/// transcript beside it and then had no row, so "Open Meeting" ended at an
/// empty detail and problems had no row to show on. A copy in the folder gets
/// a row, a status and the same tabs as a recording.
public enum AudioImport {
  /// True when the list reads this file: directly in the folder, not below it.
  public static func isInLibrary(_ source: URL, library: URL) -> Bool {
    resolvedPath(source.deletingLastPathComponent()) == resolvedPath(library)
  }

  public static func plan(
    source: URL, library: URL, now: Date, calendar: Calendar = .current,
    exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
  ) -> AudioImportPlan {
    if isInLibrary(source, library: library) {
      // Built from `library`, like `MeetingLibrary.list`, so one file has one
      // identity and a status keyed by URL finds its row.
      return AudioImportPlan(
        destination: library.appendingPathComponent(source.lastPathComponent),
        needsCopy: false, title: nil)
    }
    let kind = source.pathExtension.lowercased()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyyMMdd_HHmmss"

    var moment = now
    while true {
      let base = library.appendingPathComponent("meeting_\(formatter.string(from: moment))")
      // Companion files are named by the stem, so the stem must be free for
      // every kind of audio, not only for this one.
      let taken = ([kind] + AudioFileTypes.commonExtensions)
        .contains { exists(base.appendingPathExtension($0)) }
      if !taken {
        let title = MeetingTitle.normalized(source.deletingPathExtension().lastPathComponent)
        return AudioImportPlan(
          destination: base.appendingPathExtension(kind), needsCopy: true,
          title: title.isEmpty ? nil : title)
      }
      moment.addTimeInterval(1)
    }
  }

  /// Copies the file into the library and saves its title. Blocks for as long
  /// as the copy takes, so call it off the main actor. The original file is
  /// not changed. Throws only when the audio could not be copied: without a
  /// title the meeting is still a meeting.
  public static func perform(_ plan: AudioImportPlan, from source: URL, now: Date = Date()) throws {
    guard plan.needsCopy else { return }
    let fm = FileManager.default
    let library = plan.destination.deletingLastPathComponent()
    try fm.createDirectory(at: library, withIntermediateDirectories: true)

    // Under a hidden name until it is complete: the list skips hidden files,
    // so no row can show a half-copied file, and a failure removes only this.
    let partial = library.appendingPathComponent(".import-\(UUID().uuidString).\(plan.destination.pathExtension)")
    do {
      try fm.copyItem(at: source, to: partial)
      // A copy keeps the date of the original, and the list sorts by this date.
      try fm.setAttributes([.modificationDate: now], ofItemAtPath: partial.path)
      try fm.moveItem(at: partial, to: plan.destination)
    } catch {
      try? fm.removeItem(at: partial)
      throw error
    }

    if let title = plan.title {
      do {
        try MeetingTitle.save(title, for: plan.destination)
      } catch {
        Log.error(.app, "Could not save the title of \(plan.destination.lastPathComponent): \(error)")
      }
    }
  }

  /// The text of the question that Import Audio asks first.
  public static func promptExplanation(copiesIntoLibrary: Bool) -> String {
    let base = "Choose the meeting language. The audio file is sent to AssemblyAI."
    guard copiesIntoLibrary else { return base }
    return base + " A copy is kept in Recordings. The original file is not changed."
  }

  private static func resolvedPath(_ url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
  }
}
