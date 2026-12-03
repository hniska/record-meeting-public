import Foundation
import RecordMeetingCore

private func freshDefaults() -> UserDefaults {
  let name = "RMTests-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defaults.removePersistentDomain(forName: name)
  return defaults
}

private func touch(_ dir: URL, _ names: [String]) {
  for name in names {
    try! Data("x".utf8).write(to: dir.appendingPathComponent(name))
  }
}

func runMeetingLibraryTests() {
  do {
    section("MeetingLanguage: remembered choice, Auto-detect when none")
    let defaults = freshDefaults()
    check(MeetingLanguage.current(defaults) == .auto, "no stored choice reads as Auto-detect")
    check(MeetingLanguage.auto.code == nil, "Auto-detect sends no language code")
    // An existing user's stored value must survive the move off the dialog.
    defaults.set("sv", forKey: "lastTranscriptionLanguage")
    check(MeetingLanguage.current(defaults) == .swedish, "a stored 'sv' reads as Swedish")
    MeetingLanguage.english.save(in: defaults)
    check(TranscriptionPreferences.language(defaults) == "en", "saving writes the key the transcription reads")
    check(MeetingLanguage.current(defaults) == .english, "and reads back")
    MeetingLanguage.auto.save(in: defaults)
    check(TranscriptionPreferences.language(defaults) == nil, "Auto-detect saves as no language")
    defaults.set("fr", forKey: "lastTranscriptionLanguage")
    check(MeetingLanguage.current(defaults) == .auto, "an unknown stored value falls back to Auto-detect")
    check(MeetingLanguage.allCases.map(\.title) == ["Swedish", "English", "Auto-detect"],
          "the options, in menu order")
  }

  do {
    section("SessionPreferences: a snapshot does not follow later changes")
    let defaults = freshDefaults()
    let fresh = SessionPreferences.snapshot(defaults)
    check(fresh.language == nil && fresh.transcribeAfterRecording,
          "a new user gets Auto-detect and transcription after recording")
    MeetingLanguage.swedish.save(in: defaults)
    TranscriptionPreferences.setTranscribesAfterRecording(false, in: defaults)
    let session = SessionPreferences.snapshot(defaults)
    MeetingLanguage.english.save(in: defaults)
    TranscriptionPreferences.setTranscribesAfterRecording(true, in: defaults)
    check(session.language == "sv", "the session keeps the language it started with")
    check(!session.transcribeAfterRecording, "and the transcribe choice it started with")
  }

  do {
    section("rollingNotesURL: one sidecar per recording, swept by Delete")
    let audio = URL(fileURLWithPath: "/tmp/meeting_x.m4a")
    let expected = URL(fileURLWithPath: "/tmp/meeting_x.rolling-notes.md")
    check(audio.rollingNotesURL == expected, "audio maps to .rolling-notes.md")
    check(audio.diarizedTranscriptURL.rollingNotesURL == expected, "the transcript maps to the same file")
    check(expected.rollingNotesURL == expected, "mapping it again is a no-op")
    check(expected.notesURL == audio.notesURL, "it maps back to the recording's notes")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    touch(dir, ["meeting_a.m4a", "meeting_a.rolling-notes.md"])
    let names = RecordingFiles.all(for: dir.appendingPathComponent("meeting_a.rolling-notes.md"))
      .map(\.lastPathComponent)
    check(names == ["meeting_a.m4a", "meeting_a.rolling-notes.md"], "found from the sidecar itself")
  }

  do {
    section("MeetingLibrary: every audio file is a meeting, audio-only included")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    touch(dir, [
      "meeting_20260925_103000.m4a", "meeting_20260925_103000.diarized.txt",
      "meeting_20260925_103000.notes.md", "meeting_20260925_103000.cards.json",
      "meeting_20260924_140000.m4a", "meeting_20260924_140000.live.txt",
      "meeting_20260924_140000.rolling-notes.md",
      "meeting_20260922_090000.m4a",
      "notes.txt",
    ])
    // Oldest first on disk, so the order must come from the dates, not the listing.
    let fm = FileManager.default
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    for (i, name) in ["meeting_20260922_090000.m4a", "meeting_20260924_140000.m4a",
                      "meeting_20260925_103000.m4a"].enumerated() {
      try? fm.setAttributes([.modificationDate: base.addingTimeInterval(Double(i) * 60)],
                            ofItemAtPath: dir.appendingPathComponent(name).path)
    }
    let meetings = MeetingLibrary.list(in: dir)
    check(meetings.map { $0.audioURL.lastPathComponent } == [
      "meeting_20260925_103000.m4a", "meeting_20260924_140000.m4a", "meeting_20260922_090000.m4a",
    ], "three meetings, newest first, the stray text file ignored")
    let done = meetings[0], draft = meetings[1], bare = meetings[2]
    check(done.hasTranscript && done.hasNotes && done.hasHighlights && !done.hasLiveDraft,
          "a transcribed meeting sees its transcript, notes and highlights")
    check(!draft.hasTranscript && draft.hasLiveDraft && draft.hasRollingNotes && !draft.hasNotes,
          "a draft-only meeting sees its draft and rolling notes")
    check(!bare.hasTranscript && !bare.hasLiveDraft && !bare.hasNotes, "an audio-only meeting has nothing else")
    check(MeetingLibrary.list(in: dir, max: 2).count == 2, "max limits the list")
    check(MeetingLibrary.list(in: dir.appendingPathComponent("missing")).isEmpty,
          "a missing folder is an empty library")
    let found = MeetingLibrary.meeting(containing: done.audioURL.diarizedTranscriptURL, in: dir)
    check(found?.audioURL == done.audioURL, "a transcript URL resolves to its meeting")
    check(MeetingLibrary.meeting(containing: dir.appendingPathComponent("meeting_x.diarized.txt"), in: dir) == nil,
          "a transcript with no audio resolves to nothing")
  }

  do {
    section("MeetingLibrary: titles and search")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Stockholm")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12))!
    let dir = URL(fileURLWithPath: "/tmp")
    let today = Meeting(audioURL: dir.appendingPathComponent("meeting_20260925_103000.m4a"))
    let monday = Meeting(audioURL: dir.appendingPathComponent("meeting_20260921_090000.m4a"))
    let imported = Meeting(audioURL: dir.appendingPathComponent("board call.mp3"))
    check(today.title(now: now, calendar: calendar) == "Today 10:30", "a recording gets its date title")
    check(imported.title(now: now, calendar: calendar) == "board call", "any other file keeps its name")
    let all = [today, monday, imported]
    func search(_ q: String) -> [String] {
      MeetingLibrary.filter(all, query: q, now: now, calendar: calendar).map { $0.audioURL.lastPathComponent }
    }
    check(search("  ").count == 3, "an empty query keeps everything")
    check(search("today") == ["meeting_20260925_103000.m4a"], "matches the shown title, any case")
    check(search("21 sep") == ["meeting_20260921_090000.m4a"], "matches the shown date")
    check(search("2026-09-21") == ["meeting_20260921_090000.m4a"], "matches an ISO date")
    check(search("Board") == ["board call.mp3"], "matches a file name")
    check(search("zzz").isEmpty, "no match is an empty list")
  }

  do {
    section("MeetingStatus: each meeting reports its own state")
    let a = Meeting(audioURL: URL(fileURLWithPath: "/tmp/meeting_a.m4a"))
    var b = Meeting(audioURL: URL(fileURLWithPath: "/tmp/meeting_b.m4a"))
    b.hasTranscript = true
    let idle = MeetingActivity()
    check(MeetingStatus.resolve(a, activity: idle) == .audioSaved, "audio alone is Audio saved")
    check(MeetingStatus.resolve(b, activity: idle) == .transcriptReady, "a transcript is Transcript ready")

    var busy = MeetingActivity()
    busy.recordingURL = a.audioURL
    busy.transcribingURL = b.audioURL
    check(MeetingStatus.resolve(a, activity: busy) == .recording, "the recording meeting is Recording")
    check(MeetingStatus.resolve(b, activity: busy) == .transcribing,
          "another meeting keeps transcribing while a recording runs")
    busy.isPaused = true
    check(MeetingStatus.resolve(a, activity: busy) == .paused, "a paused recording says Paused")

    var failed = MeetingActivity()
    failed.problems[a.audioURL] = "Transcription failed: HTTP 500"
    check(MeetingStatus.resolve(a, activity: failed) == .needsAttention("Transcription failed: HTTP 500"),
          "a failure belongs to its meeting")
    check(MeetingStatus.resolve(b, activity: failed) == .transcriptReady, "and to no other meeting")
    failed.transcribingURL = a.audioURL
    check(MeetingStatus.resolve(a, activity: failed) == .transcribing, "a retry in progress wins over the old failure")

    let titles: [MeetingStatus] = [.recording, .paused, .transcribing, .transcriptReady, .audioSaved, .needsAttention("x")]
    check(titles.map(\.title) == ["Recording", "Paused", "Transcribing", "Transcript ready", "Audio saved", "Needs attention"],
          "each state has a text label, so it never depends on color")
  }

  do {
    section("LiveNoteMode: Cards are called Highlights")
    check(LiveNoteMode.cards.title == "Highlights", "the user-facing name")
    check(LiveNoteMode.cards.rawValue == "cards", "the stored value is unchanged")
  }
}
