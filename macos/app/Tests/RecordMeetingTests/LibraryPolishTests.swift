import Foundation
import RecordMeetingCore

private var utc: Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "UTC")!
  calendar.firstWeekday = 2  // Monday
  return calendar
}

/// `yyyyMMdd HH:mm` in UTC.
private func date(_ text: String) -> Date {
  let parser = DateFormatter()
  parser.locale = Locale(identifier: "en_US_POSIX")
  parser.timeZone = TimeZone(identifier: "UTC")
  parser.dateFormat = "yyyyMMdd HH:mm"
  return parser.date(from: text)!
}

private func meeting(_ name: String, modified: Date = .distantPast) -> Meeting {
  var result = Meeting(audioURL: URL(fileURLWithPath: "/recordings/\(name)"))
  result.modified = modified
  return result
}

private func sectionNames(_ sections: [MeetingSection]) -> [[String]] {
  sections.map { section in
    [section.title] + section.meetings.map { $0.audioURL.deletingPathExtension().lastPathComponent }
  }
}

private func card(_ id: String, _ kind: CardKind) -> Card {
  Card(
    id: id, kind: kind, text: id, owner: nil, due: nil, evidence: [id], startSeconds: nil,
    status: .confirmed, firstSeenPass: 1, lastSeenPass: 1,
    createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
}

func runLibraryPolishTests() {
  do {
    section("MeetingLibrary.sections: meetings are grouped by date")
    let now = date("20261111 12:00")  // A Wednesday.
    let sections = MeetingLibrary.sections(
      [
        meeting("meeting_20261111_090000.m4a"),
        meeting("meeting_20261110_170000.m4a"),
        meeting("meeting_20261109_100000.m4a"),
        meeting("meeting_20261108_100000.m4a"),
        meeting("meeting_20250101_100000.m4a"),
      ], now: now, calendar: utc)
    check(
      sectionNames(sections) == [
        ["Today", "meeting_20261111_090000"],
        ["Yesterday", "meeting_20261110_170000"],
        ["This Week", "meeting_20261109_100000"],
        ["Earlier", "meeting_20261108_100000", "meeting_20250101_100000"],
      ], "each meeting is in its section, in date order")

    let monday = date("20261109 08:00")
    check(
      sectionNames(MeetingLibrary.sections(
        [meeting("meeting_20261108_230000.m4a")], now: monday, calendar: utc))
        == [["Yesterday", "meeting_20261108_230000"]],
      "on a Monday, Sunday is Yesterday and not Earlier")

    check(MeetingLibrary.sections([], now: now, calendar: utc).isEmpty, "no meetings give no sections")
    check(
      MeetingLibrary.sections(
        [meeting("meeting_20261111_090000.m4a")], now: now, calendar: utc).map(\.title) == ["Today"],
      "a section with no meetings is left out")

    let imported = meeting("interview.m4a", modified: date("20261111 08:00"))
    check(
      sectionNames(MeetingLibrary.sections([imported], now: now, calendar: utc))
        == [["Today", "interview"]],
      "a file the app did not name uses its modification date")

    let copied = meeting("meeting_20261101_090000.m4a", modified: date("20261111 08:00"))
    check(
      MeetingLibrary.sections([copied], now: now, calendar: utc).map(\.title) == ["Earlier"],
      "a recording's name wins over its modification date, so it matches the title")

    let order = MeetingLibrary.sections(
      [meeting("meeting_20261111_110000.m4a"), meeting("meeting_20261111_090000.m4a")],
      now: now, calendar: utc)
    check(
      order.first?.meetings.map(\.audioURL.lastPathComponent)
        == ["meeting_20261111_110000.m4a", "meeting_20261111_090000.m4a"],
      "the order inside a section is the order given")

    let filtered = MeetingLibrary.filter(
      [meeting("meeting_20261111_090000.m4a"), meeting("meeting_20250101_100000.m4a")],
      query: "2025-01-01", now: now, calendar: utc)
    check(
      MeetingLibrary.sections(filtered, now: now, calendar: utc).map(\.title) == ["Earlier"],
      "search results are grouped as well")
    check(sections.map(\.id) == ["Today", "Yesterday", "This Week", "Earlier"], "the title is the identity")
  }

  do {
    section("MeetingStatus: the normal finished state is quiet in the list")
    check(MeetingStatus.transcriptReady.isQuietInList, "Transcript ready shows no badge in a row")
    for status in [
      MeetingStatus.recording, .paused, .transcribing, .audioSaved, .needsAttention("x"),
    ] {
      check(!status.isQuietInList, "\(status.title) keeps its badge")
    }
  }

  do {
    section("MeetingTitle: a title the user gave a meeting")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("meeting_20261111_090000.m4a")
    try! Data("x".utf8).write(to: audio)
    let now = date("20261111 12:00")

    check(audio.titleURL.lastPathComponent == "meeting_20261111_090000.title.txt", "the file sits beside the audio")
    check(audio.titleURL.titleURL == audio.titleURL, "mapping a title file again changes nothing")
    check(audio.diarizedTranscriptURL.titleURL == audio.titleURL, "a transcript maps to the same title file")
    check(Meeting.discover(audio).title(now: now, calendar: utc) == "Today 09:00", "without a title, the date is the title")

    try! MeetingTitle.save("  Budget\nreview  ", for: audio)
    let titled = Meeting.discover(audio)
    check(titled.title(now: now, calendar: utc) == "Budget review", "a saved title is shown, trimmed and on one line")
    check(titled.customTitle == "Budget review", "and is known as a custom title")
    check(titled.dateTitle(now: now, calendar: utc) == "Today 09:00", "the date stays available beside it")
    check(MeetingTitle.read(for: audio) == "Budget review", "and reads back")

    for query in ["budget", "Today", "2026-11-11", "meeting_20261111"] {
      check(
        MeetingLibrary.filter([titled], query: query, now: now, calendar: utc).count == 1,
        "search finds a titled meeting by \(query)")
    }

    let files = RecordingFiles.all(for: audio).map(\.lastPathComponent)
    check(files.contains("meeting_20261111_090000.title.txt"), "the title file goes to the Trash with the meeting")
    check(
      RecordingFiles.all(for: audio.titleURL).map(\.lastPathComponent) == files,
      "starting from the title file finds the same set")

    let other = dir.appendingPathComponent("meeting_20261111_0900001.m4a")
    try! Data("x".utf8).write(to: other)
    check(Meeting.discover(other).customTitle == nil, "another meeting with a longer name does not take the title")

    try! MeetingTitle.save("   \n ", for: audio)
    check(!FileManager.default.fileExists(atPath: audio.titleURL.path), "an empty title removes the file")
    check(Meeting.discover(audio).customTitle == nil, "and the date is the title again")
    try! MeetingTitle.save("", for: audio)
    check(true, "removing a title that is not there is not an error")

    let long = String(repeating: "a", count: 500)
    check(MeetingTitle.normalized(long).count == MeetingTitle.maximumLength, "a very long title is cut to the limit")

    try! "   ".write(to: audio.titleURL, atomically: true, encoding: .utf8)
    check(Meeting.discover(audio).customTitle == nil, "a title file with only spaces counts as no title")
    try! FileManager.default.removeItem(at: audio.titleURL)

    try! MeetingTitle.save("Standup", for: audio)
    check(
      MeetingLibrary.displayTitle(forFile: audio.diarizedTranscriptURL) == "Standup",
      "a notification names the meeting by its title, from a transcript path")
    check(
      MeetingLibrary.displayTitle(forFile: dir.appendingPathComponent("gone.diarized.txt")) == "gone.diarized.txt",
      "a file with no meeting falls back to its name")
  }

  do {
    section("CardGroups: a saved meeting's highlights are grouped by kind")
    let cards = [
      card("b1", .blocker), card("q1", .question), card("d1", .decision),
      card("a1", .action), card("b2", .blocker), card("r1", .risk), card("d2", .decision),
    ]
    let groups = CardGroups.byKind(cards)
    check(
      groups.map(\.title) == ["Blockers", "Decisions", "Actions", "Risks", "Questions"],
      "the kinds, in reading order")
    check(groups.first?.cards.map(\.id) == ["b1", "b2"], "the order inside a kind is the feed's order")
    check(groups[1].cards.map(\.id) == ["d1", "d2"], "for every kind")
    check(groups.flatMap(\.cards).count == cards.count, "no card is lost")
    check(CardGroups.byKind([card("r1", .risk)]).map(\.title) == ["Risks"], "a kind with no cards is left out")
    check(CardGroups.byKind([]).isEmpty, "no cards give no groups")
  }

  do {
    section("SpeakerNaming: how many speakers have a real name")
    check(SpeakerNaming.isUnnamed("SPEAKER_A"), "SPEAKER_A has no real name")
    check(SpeakerNaming.isUnnamed("SPEAKER_12"), "SPEAKER_12 has no real name")
    for name in ["Anna", "SPEAKER_", "SPEAKER_A B", "speaker_a", "MY SPEAKER_A", "You", "Others"] {
      check(!SpeakerNaming.isUnnamed(name), "\"\(name)\" counts as a name")
    }
    let progress = SpeakerNaming.progress(labels: ["Anna", "SPEAKER_B", "Bo", "SPEAKER_D"])
    check(progress.named == 2 && progress.total == 4, "two of four are named")
    check(progress.summary == "2 of 4 speakers named", "and it says so")
    check(SpeakerNaming.progress(labels: ["Anna", "Bo"]).summary == nil, "nothing is shown when all are named")
    check(SpeakerNaming.progress(labels: ["You", "Others"]).summary == nil, "a live draft has nothing to name")
    check(SpeakerNaming.progress(labels: []).summary == nil, "no speakers show nothing")
    check(SpeakerNaming.progress(labels: ["SPEAKER_A"]).summary == "0 of 1 speakers named", "none named is still said")
  }

  do {
    section("APIKeyInput: a pasted key is cleaned before it is stored")
    check(APIKeyInput.cleaned("  abc123\n") == "abc123", "whitespace and newlines at the ends are removed")
    check(APIKeyInput.cleaned("abc123") == "abc123", "a clean key does not change")
    check(APIKeyInput.cleaned(" \n\t ").isEmpty, "only whitespace is an empty key")
  }

  do {
    section("AudioFileTypes: what a drop accepts, the same as Import Audio")
    func file(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }
    for name in ["a.m4a", "a.mp3", "a.wav", "A.M4A", "a.aiff"] {
      check(AudioFileTypes.accepts(file(name)), "\(name) is accepted")
    }
    for name in ["a.txt", "a.pdf", "a.mov", "noextension"] {
      check(!AudioFileTypes.accepts(file(name)), "\(name) is not accepted")
    }
    check(!AudioFileTypes.accepts(URL(string: "https://example.com/a.mp3")!), "a web link is not accepted")
    check(
      AudioFileTypes.firstAccepted(in: [file("a.txt"), file("b.m4a"), file("c.mp3")]) == file("b.m4a"),
      "the first audio file of a drop is taken")
    check(AudioFileTypes.firstAccepted(in: [file("a.txt")]) == nil, "a drop with no audio is ignored")
  }
}
