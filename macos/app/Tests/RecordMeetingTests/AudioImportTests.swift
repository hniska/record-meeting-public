import Foundation
import RecordMeetingCore

private func utcCalendar() -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "UTC")!
  return calendar
}

/// 2026-11-09 10:15:30 UTC.
private let importMoment = utcCalendar().date(
  from: DateComponents(year: 2026, month: 11, day: 9, hour: 10, minute: 15, second: 30))!
private let importStamp = "20261109_101530"

func runAudioImportTests() {
  do {
    section("AudioImport: a file outside the library becomes a new meeting")
    let library = URL(fileURLWithPath: "/tmp/library", isDirectory: true)
    let source = URL(fileURLWithPath: "/Users/x/Desktop/Budget review.mp3")
    let plan = AudioImport.plan(
      source: source, library: library, now: importMoment, calendar: utcCalendar(), exists: { _ in false })
    check(plan.needsCopy, "a file outside the library is copied")
    check(plan.destination == library.appendingPathComponent("meeting_\(importStamp).mp3"),
          "the name has the recording format and the time of the import")
    check(plan.title == "Budget review", "the title is the file name without its extension")

    let upper = AudioImport.plan(
      source: URL(fileURLWithPath: "/Users/x/CALL.MP3"), library: library, now: importMoment,
      calendar: utcCalendar(), exists: { _ in false })
    check(upper.destination.pathExtension == "mp3", "the extension is kept, in lower case")
  }

  do {
    section("AudioImport: a file already in the library stays where it is")
    let dir = tempDir()
    try! Data("x".utf8).write(to: dir.appendingPathComponent("old.m4a"))
    // The same folder with the other spelling: /var and /private/var.
    let path = dir.path
    let other = path.hasPrefix("/private") ? String(path.dropFirst("/private".count)) : "/private" + path
    let source = URL(fileURLWithPath: other).appendingPathComponent("old.m4a")
    let plan = AudioImport.plan(
      source: source, library: dir, now: importMoment, calendar: utcCalendar(), exists: { _ in true })
    check(!plan.needsCopy, "no copy, also when the path is spelled another way")
    check(plan.title == nil, "no title: the meeting keeps the one it has")
    check(plan.destination == dir.appendingPathComponent("old.m4a"),
          "the URL has the spelling of the library, so a status keyed by URL finds the row")

    let nested = AudioImport.plan(
      source: dir.appendingPathComponent("sub/old.m4a"), library: dir, now: importMoment,
      calendar: utcCalendar(), exists: { _ in false })
    check(nested.needsCopy, "a subfolder is outside the library: the list does not read it")
  }

  do {
    section("AudioImport: a name that is taken moves on to a free one")
    let library = URL(fileURLWithPath: "/tmp/library", isDirectory: true)
    let source = URL(fileURLWithPath: "/Users/x/a.mp3")
    let first = library.appendingPathComponent("meeting_\(importStamp).mp3").path
    let plan = AudioImport.plan(
      source: source, library: library, now: importMoment, calendar: utcCalendar(),
      exists: { $0.path == first })
    check(plan.destination.lastPathComponent == "meeting_20261109_101531.mp3", "the next second is used")

    // Companion files are named by the stem, so two extensions must not share one.
    let otherKind = library.appendingPathComponent("meeting_\(importStamp).m4a").path
    let shared = AudioImport.plan(
      source: source, library: library, now: importMoment, calendar: utcCalendar(),
      exists: { $0.path == otherKind })
    check(shared.destination.lastPathComponent == "meeting_20261109_101531.mp3",
          "a recording with the same stem and another extension also takes the name")
  }

  do {
    section("AudioImport: the copy, on real files")
    let root = tempDir()
    // Not created yet: an import can be the first thing a new user does.
    let library = root.appendingPathComponent("Recordings", isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try! FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let source = outside.appendingPathComponent("Budget review.m4a")
    try! Data("audio bytes".utf8).write(to: source)
    let old = Date(timeIntervalSinceNow: -30 * 86_400)
    try! FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: source.path)

    let now = Date()
    let plan = AudioImport.plan(source: source, library: library, now: now)
    var threw = false
    do { try AudioImport.perform(plan, from: source, now: now) } catch { threw = true }

    check(!threw, "the import does not fail")
    check(FileManager.default.fileExists(atPath: source.path), "the original file stays where it was")
    check((try? Data(contentsOf: plan.destination)) == Data("audio bytes".utf8), "the copy has the same bytes")
    check(Meeting.discover(plan.destination).title() == "Budget review", "the title reads back")

    // An older recording, so the new row has something to be above.
    let earlier = library.appendingPathComponent("meeting_20240101_090000.m4a")
    try? Data("x".utf8).write(to: earlier)
    try? FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: earlier.path)

    let listed = MeetingLibrary.list(in: library)
    check(listed.first?.audioURL == plan.destination, "the new meeting is at the top of the list")
    let sections = MeetingLibrary.sections(listed)
    check(sections.first?.title == "Today" && sections.first?.meetings.first?.audioURL == plan.destination,
          "and in the section for today")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: library.path)) ?? []
    check(!names.contains { $0.hasPrefix(".") }, "no temporary file stays in the library")
  }

  do {
    section("AudioImport: a failed copy leaves nothing behind")
    let root = tempDir()
    let library = root.appendingPathComponent("Recordings", isDirectory: true)
    let missing = root.appendingPathComponent("gone.m4a")
    let plan = AudioImport.plan(source: missing, library: library, now: importMoment)
    var threw = false
    do { try AudioImport.perform(plan, from: missing, now: importMoment) } catch { threw = true }
    check(threw, "a missing source is an error")
    check(MeetingLibrary.list(in: library).isEmpty, "the list has no row for it")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: library.path)) ?? []
    check(names.isEmpty, "and the folder holds no partial file")
  }

  do {
    section("AudioImport: every kind of file Import accepts gets a row")
    let dir = tempDir()
    let flac = dir.appendingPathComponent("meeting_20261109_101530.flac")
    try! Data("x".utf8).write(to: flac)
    try! Data("x".utf8).write(to: dir.appendingPathComponent("meeting_20261109_101530.diarized.txt"))
    try! Data("x".utf8).write(to: dir.appendingPathComponent("notes-about-it.pdf"))
    check(AudioFileTypes.accepts(flac), "Import accepts this file")
    check(MeetingLibrary.list(in: dir).map(\.audioURL) == [flac], "the list shows it, and nothing else")
    check(MeetingLibrary.meeting(containing: flac.diarizedTranscriptURL, in: dir)?.audioURL == flac,
          "a notification about its transcript finds the meeting")
    check(flac.diarizedTranscriptURL.candidateAudioURLs.contains(flac),
          "and the transcript viewer finds the audio")
    check(flac.diarizedTranscriptURL.candidateAudioURLs.prefix(3).map(\.pathExtension) == ["m4a", "mp3", "wav"],
          "the usual kinds are still tried first")
  }

  do {
    section("AudioImport: the prompt says what happens to the file")
    let outside = AudioImport.promptExplanation(copiesIntoLibrary: true)
    check(outside.contains("AssemblyAI"), "it says where the audio goes")
    check(outside.contains("copy") && outside.contains("Recordings"), "it says that a copy is kept in Recordings")
    check(outside.contains("not changed"), "it says that the original stays as it is")
    let inside = AudioImport.promptExplanation(copiesIntoLibrary: false)
    check(inside.contains("AssemblyAI") && !inside.contains("copy"), "a file in the library is not copied, so no mention")
  }
}
