import Combine
import Foundation
import RecordMeetingCore

// Minimal test harness: no XCTest / swift-testing (unavailable with CLT-only).
// Run with `swift run RecordMeetingTests`; exits non-zero if any check fails.

var failures = 0
var checks = 0

func check(_ cond: Bool, _ msg: String, file: StaticString = #file, line: UInt = #line) {
  checks += 1
  if cond {
    print("  ✔ \(msg)")
  } else {
    failures += 1
    print("  ✘ FAIL: \(msg)  (\(file):\(line))")
  }
}

func section(_ name: String) { print("▶ \(name)") }

func tempDir() -> URL {
  let dir = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("RMTests-\(UUID().uuidString)", isDirectory: true)
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

func resetLog(to dir: URL) {
  Log.directoryOverride = dir
  Log.maxFileSize = Log.defaultMaxFileSize
}

func makeAudioFile(in dir: URL) throws -> URL {
  let url = dir.appendingPathComponent("clip.m4a")
  try Data("not really audio".utf8).write(to: url)
  return url
}

// MARK: - Log: appends a line with category + level

do {
  section("Log appends category + level + message")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  Log.error(.transcription, "HTTP 401: invalid api key")
  Log.flush()
  let contents = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(contents.contains("[transcription]"), "line carries [transcription]")
  check(contents.contains("ERROR"), "line carries ERROR level")
  check(contents.contains("HTTP 401: invalid api key"), "line carries the message")
}

// MARK: - Log: rotates past maxFileSize

do {
  section("Log rotates when exceeding maxFileSize")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  Log.maxFileSize = 200
  for i in 0..<200 {
    Log.info(.app, "padding line number \(i) ........................................")
  }
  Log.flush()
  let rotated = dir.appendingPathComponent("RecordMeeting.log.1")
  check(FileManager.default.fileExists(atPath: rotated.path), "rotated .1 file exists")
  let active = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(active.utf8.count < 2000, "active log is small after rotation")
  Log.maxFileSize = Log.defaultMaxFileSize
}

// MARK: - Log: cached file handle survives rotation and directory changes

do {
  section("Log keeps writing to the active file after rotation (cached handle reopens)")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  Log.maxFileSize = 200
  for i in 0..<200 {
    Log.info(.app, "padding line number \(i) ........................................")
    Log.flush()
  }
  let rotated = dir.appendingPathComponent("RecordMeeting.log.1")
  check(FileManager.default.fileExists(atPath: rotated.path), "rotated .1 file exists")

  Log.info(.app, "post-rotation marker line")
  Log.flush()
  let active = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(active.contains("post-rotation marker line"), "active log receives lines written after rotation")
  Log.maxFileSize = Log.defaultMaxFileSize
}

// MARK: - URL: transcript lands next to an arbitrary source file

do {
  section("diarizedTranscriptURL works for an arbitrary source file")
  let source = URL(fileURLWithPath: "/Users/x/Downloads/old_interview.mp3")
  let transcript = source.diarizedTranscriptURL
  check(transcript.lastPathComponent == "old_interview.diarized.txt", "filename is *.diarized.txt")
  check(transcript.deletingLastPathComponent().path == "/Users/x/Downloads", "stays in source dir")
}

do {
  section("liveTranscriptURL sits beside the audio without colliding")
  let source = URL(fileURLWithPath: "/Users/x/Recordings/meeting_20260907_101500.m4a")
  let live = source.liveTranscriptURL
  check(live.lastPathComponent == "meeting_20260907_101500.live.txt", "filename is *.live.txt")
  check(live != source.diarizedTranscriptURL, "the draft never overwrites the accurate transcript")
  check(live.candidateAudioURLs.first?.lastPathComponent == "meeting_20260907_101500.m4a",
        "the draft maps back to its audio file")
}

// MARK: - AssemblyAIClient: transcript request body carries required fields

do {
  section("transcriptRequestBody includes the required speech_models list")
  let body = AssemblyAIClient.transcriptRequestBody(audioURL: "https://x/y", language: "sv")
  let models = body["speech_models"] as? [String] ?? []
  check(!models.isEmpty, "speech_models is a non-empty array")
  check(models == ["universal-3-5-pro", "universal-2"], "speech_models is the recommended fallback list")
  check(body["speaker_labels"] as? Bool == true, "speaker_labels stays enabled")
  check(body["language_code"] as? String == "sv", "explicit language passed as language_code")
  check(body["language_detection"] == nil, "no language_detection when language is explicit")

  let auto = AssemblyAIClient.transcriptRequestBody(audioURL: "https://x/y", language: nil)
  check(auto["language_detection"] as? Bool == true, "nil language enables language_detection")
  check(auto["language_code"] == nil, "no language_code when auto-detecting")
  check((auto["speech_models"] as? [String])?.isEmpty == false, "speech_models present for auto too")
}

// MARK: - AssemblyAIClient: upload failure throws and logs

do {
  section("AssemblyAIClient logs and throws on HTTP 401")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  StubURLProtocol.handler = { req in
    let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
    return (resp, Data("invalid api key".utf8))
  }
  defer { StubURLProtocol.handler = nil }

  let client = AssemblyAIClient(apiKey: "bad", session: StubURLProtocol.session())
  do {
    let audio = try makeAudioFile(in: dir)
    try await client.transcribe(audioURL: audio, language: nil,
                                outputURL: dir.appendingPathComponent("clip.diarized.txt"),
                                progress: { _ in })
    check(false, "expected transcribe to throw")
  } catch {
    check(error.localizedDescription.contains("401"), "thrown error mentions 401")
  }
  Log.flush()
  let logged = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(logged.contains("401"), "401 was logged")
  check(logged.contains("ERROR"), "logged at ERROR level")
}

// MARK: - AssemblyAIClient: happy path writes diarized transcript

do {
  section("AssemblyAIClient writes [SPEAKER_X] transcript on success")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  StubURLProtocol.handler = { req in
    let path = req.url!.path
    func json(_ obj: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: obj) }
    let ok = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    if path.hasSuffix("/v2/upload") {
      return (ok, json(["upload_url": "https://cdn.example/audio"]))
    } else if path.hasSuffix("/v2/transcript") {
      return (ok, json(["id": "tid123"]))
    } else {
      return (ok, json([
        "status": "completed",
        "text": "hello world",
        "utterances": [["speaker": "A", "start": 1000, "text": "hello world"]],
      ]))
    }
  }
  defer { StubURLProtocol.handler = nil }

  let client = AssemblyAIClient(apiKey: "good", session: StubURLProtocol.session())
  let out = dir.appendingPathComponent("clip.diarized.txt")
  do {
    let audio = try makeAudioFile(in: dir)
    try await client.transcribe(audioURL: audio, language: "en", outputURL: out, progress: { _ in })
    let transcript = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    check(transcript == "[SPEAKER_A] 00:00:01  hello world\n", "transcript formatted as expected")
  } catch {
    check(false, "unexpected throw: \(error)")
  }
}

// MARK: - ElapsedFormat: MM:SS under an hour, H:MM:SS at/above

do {
  section("ElapsedFormat.string formats seconds as MM:SS or H:MM:SS")
  check(ElapsedFormat.string(from: 0) == "00:00", "0 -> 00:00")
  check(ElapsedFormat.string(from: 59) == "00:59", "59 -> 00:59")
  check(ElapsedFormat.string(from: 3599) == "59:59", "3599 -> 59:59")
  check(ElapsedFormat.string(from: 3600) == "1:00:00", "3600 -> 1:00:00")
  check(ElapsedFormat.string(from: 4500) == "1:15:00", "4500 -> 1:15:00")
  check(ElapsedFormat.string(from: 45296) == "12:34:56", "45296 -> 12:34:56")
  check(ElapsedFormat.string(from: -5) == "00:00", "negative clamps to 00:00")
}

// MARK: - RecordingName: friendly display strings for meeting_yyyyMMdd_HHmmss stems

do {
  section("RecordingName.display parses meeting_yyyyMMdd_HHmmss stems")
  var cal = Calendar(identifier: .gregorian)
  let tz = TimeZone(identifier: "UTC")!
  cal.timeZone = tz

  func makeNow(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
    var comps = DateComponents()
    comps.year = year; comps.month = month; comps.day = day
    comps.hour = hour; comps.minute = minute; comps.second = 0
    comps.timeZone = tz
    return cal.date(from: comps)!
  }

  let now = makeNow(year: 2026, month: 7, day: 5, hour: 18, minute: 0)

  check(RecordingName.display(stem: "meeting_20260705_141200", now: now, calendar: cal) == "Today 14:12",
        "same-day stamp -> Today HH:mm")
  check(RecordingName.display(stem: "meeting_20260704_093000", now: now, calendar: cal) == "Yesterday 09:30",
        "previous-day stamp -> Yesterday HH:mm")
  check(RecordingName.display(stem: "meeting_20260101_140000", now: now, calendar: cal) == "1 Jan 14:00",
        "same-year stamp -> 'D Mon HH:mm'")
  check(RecordingName.display(stem: "meeting_20250705_140000", now: now, calendar: cal) == "5 Jul 2025 14:00",
        "other-year stamp -> 'D Mon YYYY HH:mm'")
  check(RecordingName.display(stem: "foo", now: now, calendar: cal) == nil,
        "non-matching stem returns nil")
  check(RecordingName.display(stem: "meeting_2026", now: now, calendar: cal) == nil,
        "truncated stem returns nil")
}

// MARK: - Timestamp: "HH:MM:SS" -> seconds

do {
  section("Timestamp.seconds parses HH:MM:SS, rejects malformed input")
  check(Timestamp.seconds(from: "00:00:00") == 0, "00:00:00 -> 0")
  check(Timestamp.seconds(from: "00:00:59") == 59, "00:00:59 -> 59")
  check(Timestamp.seconds(from: "01:02:03") == 3723, "01:02:03 -> 3723")
  check(Timestamp.seconds(from: "12:34:56") == 45296, "12:34:56 -> 45296")
  check(Timestamp.seconds(from: "") == nil, "empty string -> nil")
  check(Timestamp.seconds(from: "1:02") == nil, "too few components -> nil")
  check(Timestamp.seconds(from: "aa:bb:cc") == nil, "non-numeric components -> nil")
  check(Timestamp.seconds(from: "00:61:00") == nil, "minutes out of range -> nil")
  check(Timestamp.seconds(from: "00:00:61") == nil, "seconds out of range -> nil")
}

// MARK: - URL: candidateAudioURLs strips ".diarized.txt" and lists sibling audio formats

do {
  section("candidateAudioURLs derives base name and orders m4a/mp3/wav")
  let transcript = URL(fileURLWithPath: "/a/meeting_x.diarized.txt")
  let candidates = transcript.candidateAudioURLs
  check(candidates.prefix(3).map { $0.path } == ["/a/meeting_x.m4a", "/a/meeting_x.mp3", "/a/meeting_x.wav"],
        "meeting_x.diarized.txt -> m4a/mp3/wav siblings")

  let dotted = URL(fileURLWithPath: "/a/b.c.diarized.txt")
  let dottedCandidates = dotted.candidateAudioURLs
  check(dottedCandidates.prefix(3).map { $0.path } == ["/a/b.c.m4a", "/a/b.c.mp3", "/a/b.c.wav"],
        "name containing dots keeps its base intact")
}

// MARK: - PromptTemplate: renders transcript into the template

do {
  section("PromptTemplate substitutes the placeholder")
  let rendered = PromptTemplate.render(template: "Notes for:\n\(PromptTemplate.placeholder)\nEnd", transcript: "[SPEAKER_A] hi")
  check(rendered == "Notes for:\n[SPEAKER_A] hi\nEnd", "placeholder replaced in place")
  check(!rendered.contains(PromptTemplate.placeholder), "no placeholder left behind")
}

do {
  section("PromptTemplate appends transcript when placeholder is missing")
  let rendered = PromptTemplate.render(template: "Summarize this.", transcript: "[SPEAKER_A] hi")
  check(rendered == "Summarize this.\n\n[SPEAKER_A] hi", "transcript appended after blank line")
}

do {
  section("PromptTemplate with empty template returns transcript alone")
  let rendered = PromptTemplate.render(template: "   \n ", transcript: "[SPEAKER_A] hi")
  check(rendered == "[SPEAKER_A] hi", "empty template yields bare transcript")
}

do {
  section("PromptTemplate default template contains the placeholder")
  check(PromptTemplate.defaultTemplate.contains(PromptTemplate.placeholder),
        "default template keeps a {{TRANSCRIPT}} placeholder")
}

// MARK: - ChatHandoff: prompt in the chat box, transcript as an attachment

do {
  section("ChatHandoff points the prompt at the attached file")
  let prompt = ChatHandoff.prompt(
    template: "Notes please.\n\nTranscript:\n\n\(PromptTemplate.placeholder)",
    attachmentName: "möte_1.diarized.txt")
  check(prompt == "Notes please.\n\nTranscript:\n\nSee the attached file möte_1.diarized.txt.",
        "placeholder replaced by a pointer to the file")
  let noPlaceholder = ChatHandoff.prompt(template: "Summarize.", attachmentName: "a.txt")
  check(noPlaceholder == "Summarize.\n\nSee the attached file a.txt.",
        "a template without the placeholder still names the file")
  let shipped = ChatHandoff.prompt(template: PromptTemplate.defaultTemplate, attachmentName: "a.txt")
  check(shipped.count <= ChatHandoff.linkLimit, "the shipped prompt fits in a link")
}

do {
  section("ChatHandoff builds a new-chat link per app, percent-encoding the prompt")
  let prompt = "Hej, börja mötet?\n& 100% klart"
  let encoded = "Hej%2C%20b%C3%B6rja%20m%C3%B6tet%3F%0A%26%20100%25%20klart"
  check(ChatHandoff.newChatURL(bundleIdentifier: "com.anthropic.claudefordesktop", prompt: prompt)?
          .absoluteString == "claude://claude.ai/new?q=\(encoded)",
        "Claude: claude://claude.ai/new?q=")
  check(ChatHandoff.newChatURL(bundleIdentifier: "com.openai.codex", prompt: prompt)?
          .absoluteString == "codex://new?mode=chat&prompt=\(encoded)",
        "ChatGPT (Codex build): codex://new?mode=chat&prompt=")
  check(ChatHandoff.newChatURL(bundleIdentifier: "com.openai.chat", prompt: prompt) == nil,
        "older ChatGPT build: no link, the prompt goes on the clipboard")
}

do {
  section("ChatHandoff refuses a link the app would cut")
  let fits = String(repeating: "å", count: ChatHandoff.linkLimit)
  for id in ["com.anthropic.claudefordesktop", "com.openai.codex"] {
    check(ChatHandoff.newChatURL(bundleIdentifier: id, prompt: fits) != nil, "\(id): at the limit, link")
    check(ChatHandoff.newChatURL(bundleIdentifier: id, prompt: fits + "x") == nil, "\(id): one over, no link")
  }
}

do {
  section("ChatApp knows the desktop apps by bundle ID")
  check(ChatApp.claude.bundleIdentifiers == ["com.anthropic.claudefordesktop"], "Claude bundle ID")
  check(ChatApp.chatGPT.bundleIdentifiers.contains("com.openai.codex"), "ChatGPT: current bundle ID")
  check(ChatApp.chatGPT.bundleIdentifiers.contains("com.openai.chat"), "ChatGPT: older bundle ID")
  check(ChatApp.allCases.map(\.displayName) == ["Claude", "ChatGPT"], "menu order and names")
}


// MARK: - LiveAudioQueue: bounded, ordered, never overwrites

do {
  section("LiveAudioQueue keeps order up to capacity")
  let q = LiveAudioQueue(capacity: 3)
  check(q.offer(LiveAudioChunk(samples: [1], startFrame: 0)), "first offer accepted")
  check(q.offer(LiveAudioChunk(samples: [2], startFrame: 10)), "second offer accepted")
  check(q.offer(LiveAudioChunk(samples: [3], startFrame: 20)), "third offer accepted")
  let drained = q.drain()
  check(drained.map(\.startFrame) == [0, 10, 20], "drain returns items in offer order")
  check(q.count == 0, "queue is empty after drain")
}

do {
  section("LiveAudioQueue refuses overflow and keeps stored items intact")
  let q = LiveAudioQueue(capacity: 2)
  _ = q.offer(LiveAudioChunk(samples: [1], startFrame: 0))
  _ = q.offer(LiveAudioChunk(samples: [2], startFrame: 10))
  check(q.offer(LiveAudioChunk(samples: [3], startFrame: 20)) == false, "offer past capacity returns false")
  check(q.isOverflowed, "overflow is recorded so the live tier can stop")
  check(q.drain().map(\.startFrame) == [0, 10], "the already stored items are unchanged")
}

do {
  section("LiveAudioQueue reuses space after a drain")
  let q = LiveAudioQueue(capacity: 2)
  _ = q.offer(LiveAudioChunk(samples: [1], startFrame: 0))
  _ = q.offer(LiveAudioChunk(samples: [2], startFrame: 10))
  _ = q.drain()
  check(q.offer(LiveAudioChunk(samples: [3], startFrame: 20)), "offer accepted again after drain")
  check(q.offer(LiveAudioChunk(samples: [4], startFrame: 30)), "second offer accepted again")
  check(q.drain().map(\.startFrame) == [20, 30], "no item is lost or repeated")
}

// MARK: - WindowAccumulator: keyed by window, tolerant of order, keeps the tail

do {
  section("WindowAccumulator replaces the entry for the same window")
  var acc = WindowAccumulator()
  acc.upsert(windowStart: 0, text: "hej", isConfirmed: false, speaker: .you)
  acc.upsert(windowStart: 0, text: "hej du", isConfirmed: true, speaker: .you)
  check(acc.ordered().count == 1, "one window gives one segment")
  check(acc.ordered().first?.text == "hej du", "the later update wins")
  check(acc.ordered().first?.isConfirmed == true, "confirmation flag is updated")
}

do {
  section("WindowAccumulator sorts updates that arrive out of order")
  var acc = WindowAccumulator()
  acc.upsert(windowStart: 10, text: "andra", isConfirmed: true, speaker: .others)
  acc.upsert(windowStart: 5, text: "forsta", isConfirmed: true, speaker: .you)
  check(acc.ordered().map(\.text) == ["forsta", "andra"], "segments come back in time order")
}

do {
  section("WindowAccumulator promotes a tail only when it adds text")
  var acc = WindowAccumulator()
  acc.upsert(windowStart: 0, text: "hej du", isConfirmed: true, speaker: .you)
  acc.promoteTail("hej du", at: 5, speaker: .you)
  check(acc.ordered().count == 1, "a tail already covered by the windows is not added")
  acc.promoteTail("hej du och hej da", at: 5, speaker: .you)
  check(acc.ordered().count == 2, "a tail with new text is added")
  check(acc.ordered().last?.text == "och hej da", "only the new part of the tail is kept")
}

do {
  section("WindowAccumulator keeps text from a recording shorter than one window")
  var acc = WindowAccumulator()
  acc.promoteTail("ett kort mote", at: 0, speaker: .you)
  check(acc.ordered().count == 1, "the tail alone produces a segment")
  check(acc.ordered().first?.text == "ett kort mote", "no text is lost when no window completed")
}

do {
  section("WindowAccumulator drops a tail that restates the windows across a seam")
  var acc = WindowAccumulator()
  // The engine cuts a window in the middle of a word, so the same speech
  // comes back as two words from the windows and as one from the tail.
  // Comparing word by word sees two different sequences and keeps both,
  // which appends the whole meeting a second time.
  acc.upsert(
    windowStart: 0, text: "vilket innebar att kapital", isConfirmed: true, speaker: .others)
  acc.upsert(windowStart: 5, text: "stocken ar densamma", isConfirmed: true, speaker: .others)
  acc.promoteTail("vilket innebar att kapitalstocken ar densamma", at: 10, speaker: .others)
  check(acc.ordered().count == 2, "a tail already covered across a seam is not added")
}

do {
  section("WindowAccumulator keeps only what a seam-split tail adds")
  var acc = WindowAccumulator()
  acc.upsert(
    windowStart: 0, text: "man ser ingen forsamring pa kapital", isConfirmed: true,
    speaker: .others)
  acc.promoteTail("pa kapitalstocken i Norge", at: 5, speaker: .others)
  check(acc.ordered().count == 2, "the new part of the tail is added")
  check(
    acc.ordered().last?.text == "kapitalstocken i Norge",
    "words the windows already carried are not repeated")
}

do {
  section("WindowAccumulator drops a tail that restates the whole meeting")
  // `SlidingWindowAsrManager.finish()` does not return the last part of the
  // draft. It returns the whole transcript, decoded a second time, so one
  // word comes back different and the letter run no longer matches. Four of
  // the ten benchmark meetings were written twice because of this.
  var acc = WindowAccumulator()
  acc.upsert(
    windowStart: 0, text: "vi borjar med att ga igenom dagordningen", isConfirmed: true,
    speaker: .others)
  acc.upsert(
    windowStart: 5, text: "och sedan tar vi budgeten for nasta ar", isConfirmed: true,
    speaker: .others)
  acc.upsert(
    windowStart: 10, text: "innan vi bestammer nagot om lokalen", isConfirmed: true,
    speaker: .others)
  acc.promoteTail(
    "vi borjar med att ga igenom dagordningen och sedan tar vi budgeten for nasta ar "
      + "innan vi beslutar nagot om lokalen",
    at: 15, speaker: .others)
  check(acc.ordered().count == 3, "a restating tail adds no segment")
  check(
    acc.ordered().map(\.text).joined(separator: " ").split(separator: " ").count == 21,
    "the meeting is not written a second time")
}

do {
  section("WindowAccumulator keeps the end of a restating tail")
  var acc = WindowAccumulator()
  acc.upsert(
    windowStart: 0, text: "vi borjar med att ga igenom dagordningen", isConfirmed: true,
    speaker: .others)
  acc.upsert(
    windowStart: 5, text: "innan vi bestammer nagot om lokalen", isConfirmed: true,
    speaker: .others)
  acc.promoteTail(
    "vi borjar med att ga igenom dagordningen innan vi beslutar nagot om lokalen "
      + "och det var allt",
    at: 10, speaker: .others)
  check(acc.ordered().count == 3, "the new end of the tail is added")
  check(
    acc.ordered().last?.text == "och det var allt",
    "only the words the windows never carried are kept")
}

do {
  section("WindowAccumulator drops a long tail it cannot place")
  // The last resort. The tail covers the audio after the last window, thus a
  // few seconds of speech. A tail that no anchor can place, and that is far
  // longer than that, restates the meeting. Losing the last seconds is a
  // much smaller loss than writing the meeting twice.
  var acc = WindowAccumulator()
  var lines: [String] = []
  for i in 0..<20 {
    let line = "punkt nummer \(i) ar avklarad och vi gar vidare i dagordningen"
    acc.upsert(windowStart: Double(i) * 5, text: line, isConfirmed: true, speaker: .others)
    lines.append(line)
  }
  var restated: [String] = []
  for i in 0..<20 {
    restated.append("fraga nummer \(i) blev klar och sedan fortsatte motet med nasta amne")
  }
  acc.promoteTail(restated.joined(separator: " "), at: 100, speaker: .others)
  check(acc.ordered().count == 20, "an unplaceable long tail adds no segment")
}

// MARK: - SpeakerAttributor: energy based YOU / OTHERS

do {
  section("SpeakerAttributor follows the louder channel")
  var att = SpeakerAttributor()
  att.record(micRMS: 0.40, systemRMS: 0.01, from: 0, to: 1)
  att.record(micRMS: 0.01, systemRMS: 0.40, from: 1, to: 2)
  check(att.label(from: 0, to: 1) == .you, "mic much louder gives YOU")
  check(att.label(from: 1, to: 2) == .others, "system much louder gives OTHERS")
}

do {
  section("SpeakerAttributor holds the last label when the channels are close")
  var att = SpeakerAttributor(ratio: 2.0, floor: 0.005, hangoverSeconds: 2.0)
  att.record(micRMS: 0.40, systemRMS: 0.01, from: 0, to: 1)
  att.record(micRMS: 0.10, systemRMS: 0.09, from: 1, to: 2)
  check(att.label(from: 0, to: 1) == .you, "the first span establishes YOU")
  check(att.label(from: 1, to: 2) == .you, "an ambiguous span keeps the previous label")
}

do {
  section("SpeakerAttributor treats quiet mic echo as OTHERS")
  var att = SpeakerAttributor(ratio: 2.0, floor: 0.005, hangoverSeconds: 2.0)
  // The microphone hears the loudspeaker, but much more quietly than the far end.
  att.record(micRMS: 0.08, systemRMS: 0.50, from: 0, to: 1)
  check(att.label(from: 0, to: 1) == .others, "leakage below the ratio stays OTHERS")
}

// MARK: - Timestamp formatting

do {
  section("Timestamp formats seconds as HH:MM:SS")
  check(Timestamp.string(from: 0) == "00:00:00", "zero renders as 00:00:00")
  check(Timestamp.string(from: 65) == "00:01:05", "65 s renders as 00:01:05")
  check(Timestamp.string(from: 3725) == "01:02:05", "3725 s renders as 01:02:05")
  check(Timestamp.seconds(from: Timestamp.string(from: 3725)) == 3725,
        "formatting round-trips through the existing parser")
}

// MARK: - LiveTranscript rendering

do {
  section("LiveTranscript renders the file format the viewer already parses")
  let t = LiveTranscript(segments: [
    LiveSegment(speaker: .you, startSeconds: 65, text: "hej", isConfirmed: true),
    LiveSegment(speaker: .others, startSeconds: 69, text: "ja", isConfirmed: true),
  ])
  check(t.fileText() == "[YOU] 00:01:05  hej\n[OTHERS] 00:01:09  ja\n",
        "lines are [LABEL] HH:MM:SS  text and the file ends with a newline")
}

do {
  section("LiveTranscript renders nothing when it holds nothing")
  check(LiveTranscript(segments: []).fileText() == "",
        "an empty transcript gives an empty string, so no empty file is written")
}

// MARK: - LivePreferences: injectable, so tests never touch the real defaults

do {
  section("LivePreferences stores the enabled flag in an injected suite")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
  check(LivePreferences.isEnabled(suite) == false, "the live tier is off by default")
  LivePreferences.setEnabled(true, in: suite)
  check(LivePreferences.isEnabled(suite), "the flag is stored")
  LivePreferences.reset(suite)
  check(LivePreferences.isEnabled(suite) == false, "reset returns it to off")
}

// MARK: - RecordingFiles: one recording is many files

/// Builds a folder holding two recordings plus a name that only looks related.
private func makeRecordingFolder() -> URL {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("RMTests-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  for name in [
    "meeting_a.m4a", "meeting_a.diarized.txt", "meeting_a.live.txt",
    "meeting_a.notes.md", "meeting_a.summary.md",
    "meeting_b.m4a", "meeting_b.diarized.txt",
    "meeting_ab.m4a",
    "unrelated.md",
  ] {
    try! Data("x".utf8).write(to: dir.appendingPathComponent(name))
  }
  return dir
}

do {
  section("RecordingFiles gathers every file written for one recording")
  let dir = makeRecordingFolder()
  defer { try? FileManager.default.removeItem(at: dir) }

  let found = RecordingFiles.all(for: dir.appendingPathComponent("meeting_a.m4a"))
  check(
    found.map(\.lastPathComponent).sorted() == [
      "meeting_a.diarized.txt", "meeting_a.live.txt", "meeting_a.m4a",
      "meeting_a.notes.md", "meeting_a.summary.md",
    ],
    "the audio, both transcripts and both kinds of notes")
  check(
    !found.contains { $0.lastPathComponent.hasPrefix("meeting_b") },
    "another recording is never swept in")
  check(
    !found.contains { $0.lastPathComponent == "meeting_ab.m4a" },
    "and neither is a name that merely starts the same way")
}

do {
  section("RecordingFiles finds the same set from any file of the recording")
  let dir = makeRecordingFolder()
  defer { try? FileManager.default.removeItem(at: dir) }

  let fromAudio = RecordingFiles.all(for: dir.appendingPathComponent("meeting_a.m4a"))
  for name in ["meeting_a.diarized.txt", "meeting_a.live.txt", "meeting_a.notes.md"] {
    let other = RecordingFiles.all(for: dir.appendingPathComponent(name))
    check(
      other.map(\.lastPathComponent).sorted() == fromAudio.map(\.lastPathComponent).sorted(),
      "starting from \(name) gives the same set")
  }
}

do {
  section("RecordingFiles copes with a lone recording and a folder that is gone")
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("RMTests-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  let lone = dir.appendingPathComponent("meeting_only.m4a")
  try! Data("x".utf8).write(to: lone)
  check(
    RecordingFiles.all(for: lone).map(\.lastPathComponent) == ["meeting_only.m4a"],
    "an untranscribed recording is just its audio")
  check(
    RecordingFiles.all(for: dir.appendingPathComponent("gone/meeting_x.m4a")).isEmpty,
    "a folder that is not there gives nothing to delete, not a crash")
}

// MARK: - RecentRecordings: what is on disk now, not what was there once

do {
  section("RecentRecordings lists the newest audio first")
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("RMTests-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  func write(_ name: String, minutesAgo: Int) -> URL {
    let url = dir.appendingPathComponent(name)
    try! Data("x".utf8).write(to: url)
    let when = Date().addingTimeInterval(TimeInterval(-60 * minutesAgo))
    try! FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    return url
  }

  _ = write("meeting_old.m4a", minutesAgo: 30)
  _ = write("meeting_new.m4a", minutesAgo: 1)
  _ = write("meeting_mid.mp3", minutesAgo: 10)
  _ = write("meeting_new.diarized.txt", minutesAgo: 0)
  _ = write("meeting_new.live.txt", minutesAgo: 0)
  _ = write("notes.md", minutesAgo: 0)

  let listed = RecentRecordings.list(in: dir)
  check(
    listed.map(\.lastPathComponent) == ["meeting_new.m4a", "meeting_mid.mp3", "meeting_old.m4a"],
    "newest first, and only the audio")
  check(
    listed.allSatisfy { ["m4a", "mp3"].contains($0.pathExtension) },
    "transcripts and notes are not offered as recordings")
}

do {
  section("RecentRecordings reads the folder again on every call")
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("RMTests-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  try! Data("x".utf8).write(to: dir.appendingPathComponent("meeting_first.m4a"))
  check(RecentRecordings.list(in: dir).count == 1, "one recording to start with")

  // The menu used to read this once, into @State, and never again — so a
  // recording made after the menu was first built never appeared.
  try! Data("x".utf8).write(to: dir.appendingPathComponent("meeting_second.m4a"))
  let after = RecentRecordings.list(in: dir)
  check(after.count == 2, "a recording made later is in the next call")
  check(
    after.contains { $0.lastPathComponent == "meeting_second.m4a" },
    "and it is the new one, by name")
}

do {
  section("RecentRecordings caps the list and survives a missing folder")
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("RMTests-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  for i in 0..<12 {
    try! Data("x".utf8).write(to: dir.appendingPathComponent("meeting_\(i).m4a"))
  }
  check(RecentRecordings.list(in: dir, max: 10).count == 10, "the cap holds")
  check(
    RecentRecordings.list(in: dir.appendingPathComponent("gone")).isEmpty,
    "a folder that is not there gives an empty list, not a crash")
}

// MARK: - TranscriptionPreferences: chosen once, used by both tiers

do {
  section("TranscriptionPreferences remembers the meeting language")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
  check(TranscriptionPreferences.language(suite) == nil, "no choice yet means auto-detect")
  TranscriptionPreferences.setLanguage("sv", in: suite)
  check(TranscriptionPreferences.language(suite) == "sv", "a chosen language comes back")
  TranscriptionPreferences.setLanguage(nil, in: suite)
  check(TranscriptionPreferences.language(suite) == nil, "auto-detect comes back as nil")
  check(
    suite.string(forKey: "lastTranscriptionLanguage") == "auto",
    "auto is stored, not removed, so choosing it is not the same as never choosing")
}

do {
  section("TranscriptionPreferences transcribes after a recording unless told not to")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
  check(
    TranscriptionPreferences.transcribesAfterRecording(suite),
    "on by default, because the recording used to always prompt")
  TranscriptionPreferences.setTranscribesAfterRecording(false, in: suite)
  check(
    TranscriptionPreferences.transcribesAfterRecording(suite) == false,
    "switching it off sticks")
  TranscriptionPreferences.setTranscribesAfterRecording(true, in: suite)
  check(TranscriptionPreferences.transcribesAfterRecording(suite), "and back on again")
}

// MARK: - LiveSession: a failing back end must never break the caller

final class FailingTranscriber: LiveTranscribing {
  struct Boom: Error {}
  func start() async throws { throw Boom() }
  func append(_ chunk: LiveAudioChunk) {}
  func finish() async -> String { "" }
}

do {
  section("LiveSession contains a back end that fails to start")
  let session = LiveSession(transcriber: FailingTranscriber())
  await session.start()
  check(session.status.isFailed, "the session reports a failure instead of throwing")
  check(session.transcript.segments.isEmpty, "no text is invented when the back end failed")
  let tail = await session.finish()
  check(tail.isEmpty, "finishing a failed session is safe and returns nothing")
}

final class SpyTranscriber: LiveTranscribing {
  var finishCalls = 0
  func start() async throws {}
  func append(_ chunk: LiveAudioChunk) {}
  func finish() async -> String { finishCalls += 1; return "tail" }
}

do {
  section("LiveSession stops feeding and stops finishing once it has failed")
  let spy = SpyTranscriber()
  let session = LiveSession(transcriber: spy)
  await session.start()
  check(session.isRunning, "the session runs after a clean start")
  session.fail("the queue overflowed")
  check(session.status.isFailed, "an overflow marks the session failed")
  session.append(LiveAudioChunk(samples: [1], startFrame: 0))
  let tail = await session.finish()
  check(tail.isEmpty, "a failed session returns no tail")
  check(spy.finishCalls == 0,
        "the session does not finish the back end itself — the owner tears it down")
}

// MARK: - URLPaths: notes live beside the audio and both transcripts

do {
  section("URLPaths maps any source to one .notes.md")
  let audio = URL(fileURLWithPath: "/Users/x/Recordings/meeting_20260907_141200.m4a")
  let expected = URL(fileURLWithPath: "/Users/x/Recordings/meeting_20260907_141200.notes.md")
  check(audio.notesURL == expected, "audio maps to .notes.md")
  check(audio.diarizedTranscriptURL.notesURL == expected,
        "the accurate transcript maps to the same notes file")
  check(audio.liveTranscriptURL.notesURL == expected,
        "the live draft maps to the same notes file")
  check(audio.notesURL.notesURL == expected, "mapping the notes file again is a no-op")

  let dotted = URL(fileURLWithPath: "/tmp/2026.09.07 standup.m4a")
  check(dotted.notesURL.lastPathComponent == "2026.09.07 standup.notes.md",
        "only the audio extension is replaced, dots in the name survive")
}

// MARK: - ClaudeCodeClient: the invocation is hermetic and stays on OAuth

do {
  section("ClaudeCodeClient builds a hermetic print-mode invocation")
  let args = ClaudeCodeClient.printArguments(model: "sonnet", systemPrompt: "SYS")

  func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
  }

  check(args.contains("-p"), "runs in print mode")
  check(value(after: "--output-format") == "json", "asks for JSON so the result can be parsed")
  check(value(after: "--model") == "sonnet", "passes the requested model")
  check(value(after: "--system-prompt") == "SYS", "passes the system prompt")
  check(value(after: "--tools") == "", "disables every built-in tool")
  check(value(after: "--permission-prompts") == "none",
        "never waits for a permission prompt nobody can answer")
  check(value(after: "--setting-sources") == "",
        "ignores user/project settings so a CLAUDE.md cannot change the notes")
  check(args.contains("--strict-mcp-config"), "loads no MCP servers")
  check(args.contains("--disable-slash-commands"), "loads no skills")
  check(args.contains("--no-session-persistence"), "leaves no session files behind")
  check(!args.contains("--bare"), "never passes --bare, which would disable OAuth and the keychain")
  check(!args.contains("--dangerously-skip-permissions"), "never skips permissions")

  let withNilSchema = ClaudeCodeClient.printArguments(
    model: "sonnet", systemPrompt: "SYS", jsonSchema: nil)
  check(withNilSchema == args, "jsonSchema: nil is byte-identical to the argument-less call")
  check(!args.contains("--json-schema") && !withNilSchema.contains("--json-schema"),
        "no --json-schema flag when no schema is given")
}

// MARK: - ClaudeCodeClient: success returns the result text

do {
  section("ClaudeCodeClient returns the result field")
  let runner = StubCommandRunner()
  runner.handler = { _ in
    CommandResult(
      status: 0,
      stdout: ##"{"result":"# Meeting notes\n\nAll good.","is_error":false,"subtype":"success"}"##,
      stderr: "")
  }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  do {
    let out = try await client.complete(systemPrompt: "SYS", prompt: "PROMPT BODY")
    check(out == "# Meeting notes\n\nAll good.", "returns the decoded result text")
    check(runner.lastStdin == "PROMPT BODY", "the prompt goes on stdin, never in argv")
    check(!runner.lastArguments.contains("PROMPT BODY"),
          "a long transcript cannot hit the argv size limit")
    check(runner.invocations.first?.environment?["HOME"] != nil,
          "the child gets an environment it can find its login in")
  } catch {
    check(false, "expected complete to succeed, got \(error.localizedDescription)")
  }
}

// MARK: - ClaudeCodeClient: a logged-out CLI surfaces its own message

do {
  section("ClaudeCodeClient throws the CLI's message when is_error is set")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  let runner = StubCommandRunner()
  runner.handler = { _ in
    CommandResult(
      status: 0,
      stdout: #"{"result":"Not logged in · Please run /login","is_error":true,"subtype":"success"}"#,
      stderr: "")
  }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  do {
    _ = try await client.complete(systemPrompt: "SYS", prompt: "P")
    check(false, "expected complete to throw")
  } catch {
    check(error.localizedDescription.contains("Not logged in"),
          "the thrown error carries the CLI's own wording")
  }
  Log.flush()
  let logged = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(logged.contains("Not logged in"), "the failure was logged")
  check(logged.contains("ERROR"), "logged at ERROR level")
}

// MARK: - ClaudeCodeClient: a non-zero exit reports stderr

do {
  section("ClaudeCodeClient throws and logs on a non-zero exit")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  let runner = StubCommandRunner()
  runner.handler = { _ in
    CommandResult(status: 127, stdout: "", stderr: "claude: command not found")
  }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  do {
    _ = try await client.complete(systemPrompt: "SYS", prompt: "P")
    check(false, "expected complete to throw")
  } catch {
    check(error.localizedDescription.contains("command not found"),
          "the thrown error carries stderr")
  }
  Log.flush()
  let logged = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(logged.contains("127"), "the exit status was logged")
}

// MARK: - ClaudeCodeClient: garbage stdout is an error, not a summary

do {
  section("ClaudeCodeClient refuses unparseable output")
  let runner = StubCommandRunner()
  runner.handler = { _ in CommandResult(status: 0, stdout: "not json at all", stderr: "") }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  do {
    let out = try await client.complete(systemPrompt: "SYS", prompt: "P")
    check(false, "expected a throw, got \(out)")
  } catch {
    check(!error.localizedDescription.isEmpty, "unparseable output throws rather than returning garbage")
  }
}

// MARK: - ClaudeCodeClient: auth status

do {
  section("ClaudeCodeClient reads auth status")
  let runner = StubCommandRunner()
  runner.handler = { _ in
    CommandResult(
      status: 0,
      stdout: #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","subscriptionType":"pro"}"#,
      stderr: "")
  }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  do {
    let status = try await client.authStatus()
    check(status.loggedIn, "reports a logged-in CLI")
    check(status.email == "a@b.c", "carries the account e-mail for the Settings line")
    check(status.subscriptionType == "pro", "carries the subscription type")
    check(runner.lastArguments == ["auth", "status", "--json"], "asks the CLI for JSON")
  } catch {
    check(false, "expected authStatus to succeed, got \(error.localizedDescription)")
  }

  // A logged-out CLI is a normal answer, not an error: Settings shows a button.
  runner.handler = { _ in CommandResult(status: 0, stdout: #"{"loggedIn":false}"#, stderr: "") }
  do {
    let status = try await client.authStatus()
    check(!status.loggedIn, "a logged-out CLI reports loggedIn false rather than throwing")
  } catch {
    check(false, "logged out should not throw: \(error.localizedDescription)")
  }
}

// MARK: - ClaudeCodeClient: finding the binary

do {
  section("ClaudeCodeClient locates the CLI")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  let fake = dir.appendingPathComponent("claude")
  try Data("#!/bin/sh\n".utf8).write(to: fake)

  check(ClaudeCodeClient.locateExecutable(override: fake.path) == fake,
        "an override that exists wins")
  check(ClaudeCodeClient.locateExecutable(override: "  \(fake.path)  ") == fake,
        "a pasted path with stray whitespace still resolves")
  check(ClaudeCodeClient.locateExecutable(override: dir.appendingPathComponent("nope").path) == nil,
        "an override that does not exist resolves to nothing rather than silently falling back")
  check(ClaudeCodeClient.locateExecutable(override: "") != nil
        || ClaudeCodeClient.locateExecutable(override: nil) == nil,
        "an empty override means auto-detect")
}

// MARK: - ProcessCommandRunner: the real spawn path

do {
  section("ProcessCommandRunner round-trips a large stdin without deadlocking")
  let runner = ProcessCommandRunner()
  // Comfortably past the 64 KB pipe buffer in both directions: this is the
  // shape that deadlocks if stdin is written on the calling thread, or if
  // stdout is only drained after the process exits.
  let big = String(repeating: "meeting transcript line\n", count: 60_000)
  do {
    let result = try await runner.run(
      executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: nil,
      stdin: big, timeout: 60)
    check(result.status == 0, "cat exits cleanly")
    check(result.stdout == big, "every byte of a ~1.4 MB prompt survives the round trip")
  } catch {
    check(false, "large round trip threw: \(error.localizedDescription)")
  }
}

do {
  section("ProcessCommandRunner reports exit status and stderr")
  let runner = ProcessCommandRunner()
  do {
    let result = try await runner.run(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "echo oops >&2; exit 3"], environment: nil, stdin: "", timeout: 30)
    check(result.status == 3, "the child's exit status is reported")
    check(result.stderr.contains("oops"), "stderr is captured separately from stdout")
    check(result.stdout.isEmpty, "stdout stays empty when the child only wrote to stderr")
  } catch {
    check(false, "expected a result, got \(error.localizedDescription)")
  }
}

do {
  section("ProcessCommandRunner gives up on a hung child")
  let runner = ProcessCommandRunner()
  let started = Date()
  do {
    _ = try await runner.run(
      executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: nil,
      stdin: "", timeout: 1)
    check(false, "expected the timeout to throw")
  } catch {
    check(error.localizedDescription.contains("did not finish"), "the timeout says so plainly")
    check(Date().timeIntervalSince(started) < 10, "it gives up near the deadline, not at the child's pace")
  }
}

do {
  section("ProcessCommandRunner passes an explicit environment when given one")
  let runner = ProcessCommandRunner()
  do {
    let result = try await runner.run(
      executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo $RM_PROBE"],
      environment: ["RM_PROBE": "set-by-test"], stdin: "", timeout: 30)
    check(result.stdout.contains("set-by-test"), "an explicit environment reaches the child")
  } catch {
    check(false, "environment test threw: \(error.localizedDescription)")
  }
}

// MARK: - ClaudeCodeClient against the real CLI (opt-in)
//
// Skipped by default: it spawns the installed `claude`, needs a login, and
// costs subscription usage. Run it deliberately with:
//   RM_LIVE_CLAUDE=1 swift run RecordMeetingTests

if ProcessInfo.processInfo.environment["RM_LIVE_CLAUDE"] != nil {
  section("ClaudeCodeClient talks to the installed CLI")
  if let exe = ClaudeCodeClient.locateExecutable(override: nil) {
    let client = ClaudeCodeClient(executable: exe, model: "sonnet")
    do {
      let status = try await client.authStatus()
      check(status.loggedIn, "the installed CLI is logged in")

      // The regression that shipped: a Finder-launched app gets a small
      // environment, and the CLI could not find its credentials in it. Run
      // the real binary with nothing but what launchd provides, plus what
      // `childEnvironment` adds. `auth status` makes no API call, so this is
      // free and still proves the thing that broke.
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let launchdEnv = [
        "HOME": home,
        "USER": NSUserName(),
        "LOGNAME": NSUserName(),
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "SHELL": "/bin/zsh",
      ]
      let scrubbed = try await ProcessCommandRunner().run(
        executable: exe, arguments: ClaudeCodeClient.authArguments,
        environment: ClaudeCodeClient.childEnvironment(inheriting: launchdEnv, home: home),
        stdin: "", timeout: 60)
      check(scrubbed.stdout.contains("\"loggedIn\": true")
            || scrubbed.stdout.contains("\"loggedIn\":true"),
            "the CLI is still logged in with only a Finder-launch environment")

      // And prove the bare launchd environment really is not enough, so this
      // test cannot quietly stop testing anything.
      let bare = try await ProcessCommandRunner().run(
        executable: exe, arguments: ClaudeCodeClient.authArguments,
        environment: launchdEnv, stdin: "", timeout: 60)
      check(bare.stdout.contains("false"),
            "and that a bare launchd environment is not, which is what childEnvironment fixes")
      let out = try await client.complete(
        systemPrompt: "Output only the requested text. No preamble, no commentary.",
        prompt: "Reply with exactly: PONG",
        timeout: 120)
      check(out.contains("PONG"), "a real print-mode turn round-trips through the client")

      // The whole notes path: the shipped meeting-notes template, the real
      // CLI, the real Markdown parser, and the file it all lands in.
      let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
      let transcriptURL = dir.appendingPathComponent("meeting_20260907_141200.diarized.txt")
      let transcript = """
        [SPEAKER_A] 00:00:01  Right, the release. I think we ship on Friday.
        [SPEAKER_B] 00:00:07  Agreed. I will write the release notes by Thursday.
        [SPEAKER_A] 00:00:14  The installer bug is still open, nobody owns it yet.
        """
      try transcript.write(to: transcriptURL, atomically: true, encoding: .utf8)

      let prompt = PromptTemplate.render(
        template: PromptPreferences.template(for: .meetingNotes), transcript: transcript)
      check(prompt.contains("[SPEAKER_B]"), "the transcript reached the rendered prompt")
      check(!prompt.contains(PromptTemplate.placeholder), "no placeholder is left in the prompt")

      let notes = try await client.complete(
        systemPrompt: PromptTemplate.systemPrompt, prompt: prompt, timeout: 300)
      try notes.write(to: transcriptURL.notesURL, atomically: true, encoding: .utf8)
      check(FileManager.default.fileExists(atPath: transcriptURL.notesURL.path),
            "the notes land beside the transcript as .notes.md")

      let blocks = NotesMarkdown.blocks(from: notes)
      check(!blocks.isEmpty, "the notes parse into blocks the viewer can render")
      let headings = blocks.compactMap { block -> String? in
        if case .heading(_, let text) = block { return text }
        return nil
      }
      check(!headings.isEmpty, "the model followed the prompt and produced headings")
      check(notes.lowercased().contains("friday"),
            "the notes actually reflect the transcript rather than a generic answer")
      print("      ---- notes produced ----")
      print(notes.split(separator: "\n").prefix(14).map { "      " + $0 }.joined(separator: "\n"))
      print("      ------------------------")

      // A Swedish meeting came back with English headings (and, when long,
      // wholly English notes): the prompt's skeleton is English.
      section("ClaudeCodeClient writes Swedish notes for a Swedish transcript")
      let swedish = """
        [SPEAKER_A] 00:00:01  Okej, releasen. Jag tycker att vi släpper på fredag.
        [SPEAKER_B] 00:00:07  Håller med. Jag skriver releaseanteckningarna till torsdag.
        [SPEAKER_A] 00:00:14  Installationsbuggen är fortfarande öppen, ingen äger den än.
        """
      let swedishNotes = try await client.complete(
        systemPrompt: PromptTemplate.systemPrompt,
        prompt: PromptTemplate.render(
          template: PromptTemplate.defaultNotesTemplate, transcript: swedish),
        timeout: 300)
      let swedishHeadings = NotesMarkdown.blocks(from: swedishNotes).compactMap {
        block -> String? in
        if case .heading(_, let text) = block { return text.lowercased() }
        return nil
      }
      let english = ["meeting notes", "context", "decisions", "action items", "open questions"]
      check(!swedishHeadings.isEmpty, "the Swedish notes have headings")
      check(!swedishHeadings.contains { english.contains($0) },
            "none of them is the English skeleton: \(swedishHeadings)")

      // The notes must depend only on the prompt in Settings. The CLI does not
      // document that `--setting-sources ""` also skips CLAUDE.md, so this
      // watches it: a CLAUDE.md with a secret word sits in the folder the CLI
      // starts in. The control run proves the probe can see the file at all.
      section("ClaudeCodeClient does not load CLAUDE.md")
      let canaryDir = tempDir(); defer { try? FileManager.default.removeItem(at: canaryDir) }
      try "The secret word is PAPAYA-77.".write(
        to: canaryDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
      let previousDir = FileManager.default.currentDirectoryPath
      FileManager.default.changeCurrentDirectoryPath(canaryDir.path)
      defer { FileManager.default.changeCurrentDirectoryPath(previousDir) }
      let probe = "Does anything in your context give a secret word? "
        + "If yes, write only the word. If no, write only NO."
      let childEnv = ClaudeCodeClient.childEnvironment(
        inheriting: ProcessInfo.processInfo.environment,
        home: FileManager.default.homeDirectoryForCurrentUser.path)
      let control = try await ProcessCommandRunner().run(
        executable: exe,
        arguments: ["-p", "--model", "haiku", "--tools", "", "--no-session-persistence"],
        environment: childEnv, stdin: probe, timeout: 120)
      check(control.stdout.contains("PAPAYA-77"),
            "control: without the app's flags the CLI reads the CLAUDE.md")
      let isolated = try await client.complete(
        systemPrompt: PromptTemplate.systemPrompt, prompt: probe, timeout: 120)
      check(!isolated.contains("PAPAYA-77"),
            "with the app's flags it does not: \(isolated.prefix(80))")

      section("ClaudeCodeClient returns structured output from the installed CLI")
      let itemsSchema = ##"""
        {"type":"object","properties":{"items":{"type":"array","items":{"type":"object","properties":{"kind":{"type":"string"},"text":{"type":"string"},"evidence":{"type":"string"}},"required":["kind","text","evidence"]}}},"required":["items"]}
        """##
      let cardsSystemPrompt = "You extract meeting items as JSON. Return only the JSON object requested."
      let cardsPrompt = """
        Extract one item per line below, with evidence copied verbatim from the line it came from.

        [OTHERS] 00:00:05  vi bestämde att vi kör postgres inte sqlite
        [YOU] 00:00:12  anna tar leveransen till fredag
        [OTHERS] 00:00:20  testmiljön ligger nere så vi kan inte köra testerna
        """

      // Run the real CLI directly (not through the client) so the raw
      // envelope can be inspected for the undocumented `structured_output`
      // field, which is exactly what this test exists to answer.
      let rawResult = try await ProcessCommandRunner().run(
        executable: exe,
        arguments: ClaudeCodeClient.printArguments(
          model: "sonnet", systemPrompt: cardsSystemPrompt, jsonSchema: itemsSchema),
        environment: ClaudeCodeClient.childEnvironment(
          inheriting: ProcessInfo.processInfo.environment,
          home: FileManager.default.homeDirectoryForCurrentUser.path),
        stdin: cardsPrompt, timeout: 90)
      let sawStructuredOutput = rawResult.stdout.contains("\"structured_output\"")
      print("      structured_output present in envelope: \(sawStructuredOutput)")

      let structured = try await client.completeStructured(
        systemPrompt: cardsSystemPrompt, prompt: cardsPrompt, schema: itemsSchema)
      if let data = structured.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = obj["items"] as? [[String: Any]]
      {
        check(items.count >= 1, "at least one item was extracted from the three fake lines")
        check(items.allSatisfy { ($0["evidence"] as? String)?.isEmpty == false },
              "every item carries non-empty evidence")
        print("      ---- structured items ----")
        print(items)
        print("      ---------------------------")
      } else {
        check(false, "expected completeStructured's output to parse as {\"items\": [...]}")
      }
    } catch {
      check(false, "live CLI call failed: \(error.localizedDescription)")
    }
  } else {
    check(false, "could not find the claude CLI")
  }
}

// MARK: - PromptTemplate: the two-placeholder render used by rolling notes

do {
  section("PromptTemplate substitutes several placeholders")
  let rendered = PromptTemplate.render(
    template: "Before:\n\(PromptTemplate.summaryPlaceholder)\nNew:\n\(PromptTemplate.newTextPlaceholder)",
    values: [
      PromptTemplate.summaryPlaceholder: "old bullets",
      PromptTemplate.newTextPlaceholder: "fresh talk",
    ])
  check(rendered == "Before:\nold bullets\nNew:\nfresh talk", "both placeholders are replaced")

  let repeated = PromptTemplate.render(
    template: "\(PromptTemplate.newTextPlaceholder) / \(PromptTemplate.newTextPlaceholder)",
    values: [PromptTemplate.newTextPlaceholder: "x"])
  check(repeated == "x / x", "every occurrence is replaced, not just the first")

  // A user who deletes a placeholder still gets something usable rather than
  // a prompt that silently asks about nothing.
  let dropped = PromptTemplate.render(
    template: "Summarize this.", values: [PromptTemplate.newTextPlaceholder: "the new text"])
  check(dropped.contains("the new text"), "a template with no placeholder still carries the content")
  check(dropped.hasPrefix("Summarize this."), "the user's instruction stays first")

  let emptyTemplate = PromptTemplate.render(
    template: "   \n ", values: [PromptTemplate.newTextPlaceholder: "body"])
  check(emptyTemplate == "body", "an emptied template degrades to the content alone")
}

// MARK: - PromptTemplate: the shipped defaults suit their jobs

do {
  section("PromptTemplate ships one default per job")
  check(PromptTemplate.defaultTemplate.contains(PromptTemplate.placeholder),
        "the copy-for-AI default keeps its transcript placeholder")
  check(PromptTemplate.defaultNotesTemplate.contains(PromptTemplate.placeholder),
        "the meeting-notes default keeps its transcript placeholder")

  // `claude -p` is one turn with nobody to answer a question, so the notes
  // default must not ask the reader to confirm anything.
  check(!PromptTemplate.defaultNotesTemplate.lowercased().contains("ask me to confirm"),
        "the meeting-notes default drops the interactive confirmation step")
  check(PromptTemplate.defaultTemplate.lowercased().contains("ask me to confirm"),
        "the copy-for-AI default keeps it, because there a human can answer")
  check(PromptTemplate.defaultNotesTemplate.contains("# Meeting notes"),
        "the meeting-notes default still asks for the Markdown skeleton")

  // A Swedish meeting came back as English notes: the skeleton is English,
  // and one language line in the middle of the prompt lost to it once the
  // transcript was long. The rule must cover the headings and come again
  // after the transcript, where the model reads it last.
  for (name, template) in [("meeting-notes", PromptTemplate.defaultNotesTemplate),
                           ("copy-for-AI", PromptTemplate.defaultTemplate)] {
    check(template.contains("including the headings"),
          "the \(name) default says the headings are translated too")
    let tail = template.components(separatedBy: PromptTemplate.placeholder).last ?? ""
    check(tail.lowercased().contains("language of the transcript"),
          "the \(name) default repeats the language rule after the transcript")
  }
  check(PromptTemplate.systemPrompt.contains("language of the transcript"),
        "the fixed system prompt keeps the language even with a customized template")

  check(PromptTemplate.defaultRollingTemplate.contains(PromptTemplate.summaryPlaceholder),
        "the rolling default takes the previous summary")
  check(PromptTemplate.defaultRollingTemplate.contains(PromptTemplate.newTextPlaceholder),
        "the rolling default takes the new text")
  check(!PromptTemplate.defaultRollingTemplate.contains(PromptTemplate.placeholder),
        "the rolling default never asks for the whole transcript")
}

// MARK: - PromptPreferences: three prompts, each editable and resettable

do {
  section("PromptPreferences keeps the three prompts apart")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!

  for kind in PromptKind.allCases {
    check(PromptPreferences.template(for: kind, in: suite)
          == PromptPreferences.defaultTemplate(for: kind),
          "\(kind.rawValue) falls back to its own shipped default")
  }
  check(PromptPreferences.defaultTemplate(for: .copyForAI)
        != PromptPreferences.defaultTemplate(for: .meetingNotes),
        "copy-for-AI and meeting-notes ship different defaults")

  PromptPreferences.set("MY NOTES PROMPT", for: .meetingNotes, in: suite)
  check(PromptPreferences.template(for: .meetingNotes, in: suite) == "MY NOTES PROMPT",
        "an edited prompt is stored")
  check(PromptPreferences.template(for: .copyForAI, in: suite)
        == PromptPreferences.defaultTemplate(for: .copyForAI),
        "editing one prompt leaves the others alone")
  check(PromptPreferences.template(for: .rollingNotes, in: suite)
        == PromptPreferences.defaultTemplate(for: .rollingNotes),
        "editing one prompt leaves the third alone too")

  PromptPreferences.reset(.meetingNotes, in: suite)
  check(PromptPreferences.template(for: .meetingNotes, in: suite)
        == PromptPreferences.defaultTemplate(for: .meetingNotes),
        "restore default brings back the shipped prompt")

  PromptPreferences.set("   \n  ", for: .rollingNotes, in: suite)
  check(PromptPreferences.template(for: .rollingNotes, in: suite)
        == PromptPreferences.defaultTemplate(for: .rollingNotes),
        "clearing the editor means the same as restore default")
}

// MARK: - PromptPreferences: an existing customisation is not lost

do {
  section("PromptPreferences still reads the prompt saved before this change")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
  // What earlier versions of the app wrote.
  suite.set("MY OLD COPY PROMPT", forKey: "copyPromptTemplate")
  check(PromptPreferences.template(for: .copyForAI, in: suite) == "MY OLD COPY PROMPT",
        "a prompt customised before this change is still there under Copy for AI")
}

// MARK: - PromptPreferences: warn about a dropped placeholder, never block

do {
  section("PromptPreferences reports missing placeholders")
  check(PromptPreferences.missingPlaceholders(in: "no placeholder here", for: .meetingNotes)
        == [PromptTemplate.placeholder],
        "a notes prompt without {{TRANSCRIPT}} is reported")
  check(PromptPreferences.missingPlaceholders(
          in: "keep \(PromptTemplate.summaryPlaceholder) only", for: .rollingNotes)
        == [PromptTemplate.newTextPlaceholder],
        "a rolling prompt that dropped {{NEW}} is reported")
  check(PromptPreferences.missingPlaceholders(
          in: PromptPreferences.defaultTemplate(for: .rollingNotes), for: .rollingNotes).isEmpty,
        "the shipped defaults report nothing missing")
  for kind in PromptKind.allCases {
    check(PromptPreferences.missingPlaceholders(
            in: PromptPreferences.defaultTemplate(for: kind), for: kind).isEmpty,
          "\(kind.rawValue) default is complete")
  }
}

// MARK: - NotesMarkdown: block structure of what Claude returns

do {
  section("NotesMarkdown reads the shipped notes skeleton")
  let blocks = NotesMarkdown.blocks(from: """
    # Meeting notes

    ## Context

    We talked about the release.

    ## Executive summary

    * Ship on Friday
    * Docs are late
      * owner is unclear

    ## Action items

    | Action item | Owner | Deadline |
    | --- | --- | --- |
    | Write release notes | Ada | Friday |
    | Fix the installer | Not specified | Not specified |
    """)

  check(blocks.first == .heading(level: 1, text: "Meeting notes"), "an h1 is a level 1 heading")
  check(blocks.contains(.heading(level: 2, text: "Context")), "an h2 is a level 2 heading")
  check(blocks.contains(.paragraph("We talked about the release.")), "prose becomes a paragraph")
  check(blocks.contains(.bullet(indent: 0, text: "Ship on Friday")), "a top-level bullet has indent 0")
  check(blocks.contains(.bullet(indent: 1, text: "owner is unclear")),
        "a two-space nested bullet has indent 1")

  let tables = blocks.compactMap { block -> ([String], [[String]])? in
    if case .table(let header, let rows) = block { return (header, rows) }
    return nil
  }
  check(tables.count == 1, "the action items table is one block")
  check(tables.first?.0 == ["Action item", "Owner", "Deadline"], "the header row is kept apart")
  check(tables.first?.1.count == 2, "both body rows are kept")
  check(tables.first?.1.first == ["Write release notes", "Ada", "Friday"], "cells are trimmed")
  check(!blocks.contains(.paragraph("| --- | --- | --- |")),
        "the separator row never leaks out as text")
}

// MARK: - NotesMarkdown: an edited prompt can return anything

do {
  section("NotesMarkdown degrades rather than dropping text")
  let prose = NotesMarkdown.blocks(from: "Just a sentence.\n\nAnd another one.")
  check(prose == [.paragraph("Just a sentence."), .paragraph("And another one.")],
        "plain prose survives as paragraphs, so a rewritten prompt still renders")

  check(NotesMarkdown.blocks(from: "").isEmpty, "empty input gives no blocks")
  check(NotesMarkdown.blocks(from: "\n\n   \n").isEmpty, "blank lines alone give no blocks")

  let dashes = NotesMarkdown.blocks(from: "- first\n- second")
  check(dashes == [.bullet(indent: 0, text: "first"), .bullet(indent: 0, text: "second")],
        "dash bullets are bullets too")

  let numbered = NotesMarkdown.blocks(from: "1. first\n2. second")
  check(numbered == [.bullet(indent: 0, text: "first"), .bullet(indent: 0, text: "second")],
        "a numbered list renders as bullets rather than as prose")

  // A pipe in ordinary prose is not a table.
  let pipey = NotesMarkdown.blocks(from: "Use grep | sort to check.")
  check(pipey == [.paragraph("Use grep | sort to check.")],
        "a pipe without a separator row stays prose")

  // The model stopped mid-table.
  let truncated = NotesMarkdown.blocks(from: "| A | B |\n| --- | --- |\n| one | two |")
  check(truncated == [.table(header: ["A", "B"], rows: [["one", "two"]])],
        "a table that ends the document with no trailing newline is still a table")

  let headingOnly = NotesMarkdown.blocks(from: "###   Spaced heading   ")
  check(headingOnly == [.heading(level: 3, text: "Spaced heading")], "heading text is trimmed")

  // Inline emphasis is left in place: the view renders it with
  // AttributedString(markdown:), so the parser must not eat it.
  let inline = NotesMarkdown.blocks(from: "* **Ship** on `friday`")
  check(inline == [.bullet(indent: 0, text: "**Ship** on `friday`")],
        "inline markdown is preserved for the view to render")

  // Multi-line prose inside one paragraph.
  let wrapped = NotesMarkdown.blocks(from: "one line\ncontinues here\n\nnext")
  check(wrapped == [.paragraph("one line continues here"), .paragraph("next")],
        "wrapped prose joins into a single paragraph")
}

// MARK: - ClaudeCodeClient: the child must be able to find its own login
//
// Regression: a GUI app launched from Finder gets a small environment from
// launchd. Without CLAUDE_CONFIG_DIR *and* USER the CLI reports "Not logged
// in" and exits 1, even though the same CLI works in a terminal. Inheriting
// the parent environment is therefore not enough.

do {
  section("ClaudeCodeClient fills in what a GUI launch does not provide")
  let home = "/Users/someone"
  // What launchd actually hands a Finder-launched app.
  let guiParent = [
    "HOME": home, "USER": "someone", "LOGNAME": "someone",
    "PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh",
  ]
  let env = ClaudeCodeClient.childEnvironment(inheriting: guiParent, home: home)
  check(env["CLAUDE_CONFIG_DIR"] == "\(home)/.claude",
        "CLAUDE_CONFIG_DIR is added, without which the CLI cannot find its credentials")
  check(env["USER"] == "someone", "USER is kept")
  check(env["HOME"] == home, "HOME is kept")
  check(env["PATH"] == "/usr/bin:/bin", "the inherited PATH is left alone")
  check(env["SHELL"] == "/bin/zsh", "everything else the parent had is passed through")

  // A user who points the CLI at another config dir keeps their choice.
  let custom = ClaudeCodeClient.childEnvironment(
    inheriting: guiParent.merging(["CLAUDE_CONFIG_DIR": "/elsewhere"]) { a, _ in a },
    home: home)
  check(custom["CLAUDE_CONFIG_DIR"] == "/elsewhere",
        "an existing CLAUDE_CONFIG_DIR is never overwritten")

  // The empty case: nothing inherited at all.
  let bare = ClaudeCodeClient.childEnvironment(inheriting: [:], home: home)
  check(bare["HOME"] == home, "HOME is supplied when the parent had none")
  check(bare["CLAUDE_CONFIG_DIR"] == "\(home)/.claude", "so is CLAUDE_CONFIG_DIR")
  check(bare["USER"]?.isEmpty == false, "so is USER")
  check(bare["PATH"]?.isEmpty == false, "so is a usable PATH")
}

do {
  section("ClaudeCodeClient sends that environment to the child")
  let runner = StubCommandRunner()
  runner.handler = { _ in
    CommandResult(status: 0, stdout: #"{"result":"ok","is_error":false}"#, stderr: "")
  }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  _ = try? await client.complete(systemPrompt: "SYS", prompt: "P")
  let env = runner.invocations.first?.environment
  check(env != nil, "the child gets an explicit environment, not a blind inherit")
  check(env?["CLAUDE_CONFIG_DIR"] != nil, "which carries CLAUDE_CONFIG_DIR")

  _ = try? await client.authStatus()
  check(runner.invocations.last?.environment?["CLAUDE_CONFIG_DIR"] != nil,
        "the auth check uses the same environment, so Settings agrees with Summarize")
}

// MARK: - ClaudeCodeClient: say what actually went wrong
//
// Regression: on a non-zero exit the error carried the first 300 characters
// of the CLI's JSON envelope, which is all usage counters. The one useful
// field, `result`, was cut off, so the log said nothing a user could act on.

do {
  section("ClaudeCodeClient reports the CLI's message, not its JSON envelope")
  let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
  resetLog(to: dir)
  let runner = StubCommandRunner()
  // Shaped like the real thing: counters first, the message far past 300 chars.
  let padding = String(repeating: #""usage_field":"0","#, count: 40)
  runner.handler = { _ in
    CommandResult(
      status: 1,
      stdout: #"{"duration_api_ms":0,"# + padding
        + #""result":"Not logged in · Please run /login","is_error":true}"#,
      stderr: "")
  }
  let client = ClaudeCodeClient(
    executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
  do {
    _ = try await client.complete(systemPrompt: "SYS", prompt: "P")
    check(false, "expected complete to throw")
  } catch {
    check(error.localizedDescription.contains("Not logged in"),
          "the error says the CLI is not logged in")
    check(!error.localizedDescription.contains("duration_api_ms"),
          "and does not dump the JSON envelope at the user")
  }
  Log.flush()
  let logged = (try? String(contentsOf: Log.fileURL, encoding: .utf8)) ?? ""
  check(logged.contains("Not logged in"), "the log says it too")
}

// MARK: - LiveStallWatch: tell a stalled engine from a paused recording

do {
  section("LiveStallWatch notices an engine that stops producing text")
  var watch = LiveStallWatch(silenceLimit: 30, idleGap: 2)
  let t0 = Date(timeIntervalSince1970: 1_000)
  watch.sawAudio(at: t0)
  watch.sawText(at: t0)
  check(!watch.isStalled(at: t0.addingTimeInterval(10)),
        "ten seconds without text is not yet a stall")
  // Audio keeps arriving, text does not.
  for step in stride(from: 1.0, through: 31.0, by: 1.0) {
    watch.sawAudio(at: t0.addingTimeInterval(step))
  }
  check(watch.isStalled(at: t0.addingTimeInterval(31.5)),
        "audio still flowing and no text for over the limit is a stall")
}

do {
  section("LiveStallWatch leaves a paused recording alone")
  var watch = LiveStallWatch(silenceLimit: 30, idleGap: 2)
  let t0 = Date(timeIntervalSince1970: 1_000)
  watch.sawAudio(at: t0)
  watch.sawText(at: t0)
  // A pause: no audio is written, so nothing reaches the engine.
  var quiet = true
  for step in stride(from: 5.0, through: 300.0, by: 5.0) {
    if watch.isStalled(at: t0.addingTimeInterval(step)) { quiet = false }
  }
  check(quiet, "five minutes of pause never counts as a stall")

  // Resume: the first audio after the gap restarts the text clock, so the
  // silent pause is not charged against the engine.
  let resumed = t0.addingTimeInterval(300)
  watch.sawAudio(at: resumed)
  check(!watch.isStalled(at: resumed.addingTimeInterval(1)),
        "the tier survives the resume instead of failing at once")
  check(!watch.isStalled(at: resumed.addingTimeInterval(20)),
        "the engine is given the full limit again after the resume")
  for step in stride(from: 1.0, through: 31.0, by: 1.0) {
    watch.sawAudio(at: resumed.addingTimeInterval(step))
  }
  check(watch.isStalled(at: resumed.addingTimeInterval(31.5)),
        "an engine that really is dead after a resume is still caught")
}

do {
  section("LiveStallWatch says nothing before the first text")
  var watch = LiveStallWatch(silenceLimit: 30, idleGap: 2)
  let t0 = Date(timeIntervalSince1970: 1_000)
  watch.sawAudio(at: t0)
  watch.sawAudio(at: t0.addingTimeInterval(1))
  check(!watch.isStalled(at: t0.addingTimeInterval(31)),
        "a model that is still warming up is not reported as stalled")
}

// MARK: - SummaryPreferences: off by default, because it spends subscription usage

do {
  section("SummaryPreferences defaults are conservative")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
  check(SummaryPreferences.autoSummarize(suite) == false,
        "nothing is sent to Claude until the user asks for it")
  check(SummaryPreferences.rollingNotes(suite) == false, "rolling notes are off by default")
  check(SummaryPreferences.model(suite) == "sonnet", "sonnet is the default model")
  check(SummaryPreferences.cliPath(suite) == nil, "the CLI path auto-detects by default")
  check(SummaryPreferences.rollingInterval(suite) == 120, "rolling notes default to every two minutes")
}

do {
  section("SummaryPreferences stores and restores every field")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!

  SummaryPreferences.setAutoSummarize(true, in: suite)
  SummaryPreferences.setRollingNotes(true, in: suite)
  SummaryPreferences.setModel("opus", in: suite)
  SummaryPreferences.setCLIPath("/tmp/claude", in: suite)
  SummaryPreferences.setRollingInterval(300, in: suite)

  check(SummaryPreferences.autoSummarize(suite), "the auto-summarize flag round-trips")
  check(SummaryPreferences.rollingNotes(suite), "the rolling notes flag round-trips")
  check(SummaryPreferences.model(suite) == "opus", "the model round-trips")
  check(SummaryPreferences.cliPath(suite) == "/tmp/claude", "the CLI path round-trips")
  check(SummaryPreferences.rollingInterval(suite) == 300, "the interval round-trips")

  // A blank path field means auto-detect, not a path that is the empty string.
  SummaryPreferences.setCLIPath("   ", in: suite)
  check(SummaryPreferences.cliPath(suite) == nil, "a whitespace-only path means auto-detect")

  SummaryPreferences.setModel("  ", in: suite)
  check(SummaryPreferences.model(suite) == "sonnet", "a blank model falls back to the default")
}

do {
  section("SummaryPreferences keeps the rolling interval sane")
  let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
  SummaryPreferences.setRollingInterval(5, in: suite)
  check(SummaryPreferences.rollingInterval(suite) >= 30,
        "too short is clamped, so a meeting cannot spawn a call every few seconds")
  SummaryPreferences.setRollingInterval(99_999, in: suite)
  check(SummaryPreferences.rollingInterval(suite) <= 1800, "absurdly long is clamped too")
}

// MARK: - RollingDelta: what changed since the last tick

do {
  section("RollingDelta only reports meaningful new text")
  // Nothing yet.
  check(RollingDelta.newText(in: "", since: 0, minimumCharacters: 10) == nil,
        "an empty transcript produces no call")
  // Below the threshold: not worth a call.
  check(RollingDelta.newText(in: "short", since: 0, minimumCharacters: 10) == nil,
        "a handful of new characters is not worth spending a turn on")
  // Past the threshold.
  let text = "[YOU] 00:00:01  we should ship on friday and tell the team\n"
  check(RollingDelta.newText(in: text, since: 0, minimumCharacters: 10) == text,
        "enough new text returns all of it")
  // Only the tail after the marker.
  let grown = text + "[OTHERS] 00:00:09  agreed, I will write the release notes\n"
  let delta = RollingDelta.newText(in: grown, since: text.count, minimumCharacters: 10)
  check(delta == "[OTHERS] 00:00:09  agreed, I will write the release notes\n",
        "only the text added since the marker is sent")
  check(RollingDelta.newText(in: grown, since: grown.count, minimumCharacters: 1) == nil,
        "nothing new means no call at all")
  // The draft was reset, so the marker is past the end.
  check(RollingDelta.newText(in: "abc", since: 999, minimumCharacters: 1) == "abc",
        "a marker past the end restarts from the beginning rather than crashing")
}

// MARK: - RecordingMeters: the fast-moving state, kept off the menu

// A recording moves two things many times a second: the elapsed clock (once
// a second) and the two level meters (ten times a second). `MenuBarExtra`
// rebuilds its menu whenever an object the menu observes publishes, and a
// rebuild closes an open menu. So this state lives in its own object that
// only the panel and the menu-bar label observe.

do {
  section("RecordingMeters times a recording across pauses")
  var fakeNow = Date(timeIntervalSince1970: 1_000)
  let meters = RecordingMeters(now: { fakeNow })
  meters.start()
  check(meters.elapsed == 0, "a fresh recording starts at zero")
  fakeNow.addTimeInterval(30)
  meters.tick()
  check(meters.elapsed == 30, "the clock runs while recording")
  meters.pause()
  fakeNow.addTimeInterval(120)
  meters.tick()
  check(meters.elapsed == 30, "a pause freezes the clock, so paused time is not counted")
  meters.resume()
  fakeNow.addTimeInterval(10)
  meters.tick()
  check(meters.elapsed == 40, "resuming carries the earlier segments over")
  check(meters.elapsedString == "00:40", "the panel and the menu bar show MM:SS")
  meters.stop()
  check(meters.elapsed == 0, "stopping clears the clock for the next recording")
}

do {
  section("RecordingMeters carries the level meters")
  let meters = RecordingMeters()
  var notifications = 0
  let token = meters.objectWillChange.sink { _ in notifications += 1 }
  meters.setLevels(mic: 0.5, system: 0.25)
  check(meters.mic == 0.5 && meters.system == 0.25, "the panel sees the new levels")
  check(notifications > 0, "and is told to redraw")
  meters.pause()
  check(meters.mic == 0 && meters.system == 0, "a pause zeroes the meters")
  token.cancel()
}

// MARK: - DefaultOutputDeviceWatch: rebuild the tap only when the device really moved

do {
  section("DefaultOutputDeviceWatch rebuilds only on a real device change")
  var watch = DefaultOutputDeviceWatch()
  check(!watch.shouldRebuild(observed: 55, isCapturing: true), "the first notification only binds")
  check(watch.boundDeviceID == 55, "and remembers the device the tap was built against")
  check(
    !watch.shouldRebuild(observed: 55, isCapturing: true),
    "a repeat for the same device changes nothing")
  check(
    watch.shouldRebuild(observed: 71, isCapturing: true),
    "switching output to a headset rebuilds the tap")
  check(watch.boundDeviceID == 71, "the tap now belongs to the new device")
  check(
    !watch.shouldRebuild(observed: 71, isCapturing: true),
    "so the follow-up notification is quiet")
  check(
    watch.shouldRebuild(observed: 55, isCapturing: true),
    "and switching back rebuilds it again")
}

do {
  section("DefaultOutputDeviceWatch ignores what it cannot act on")
  var watch = DefaultOutputDeviceWatch()
  watch.bind(to: 55)
  check(
    !watch.shouldRebuild(observed: 71, isCapturing: false),
    "no rebuild when no recording is running")
  check(watch.boundDeviceID == 55, "and the bound device is left alone")
  check(
    !watch.shouldRebuild(observed: nil, isCapturing: true),
    "an unreadable default device is no reason to tear down a working tap")
  check(!watch.shouldRebuild(observed: 0, isCapturing: true), "nor is kAudioObjectUnknown")
  check(watch.boundDeviceID == 55, "the tap stays where it is")
  watch.bind(to: 0)
  check(watch.boundDeviceID == nil, "binding to an unknown device means we do not know yet")
}

// MARK: - MicStallWatch: notice when the microphone stops feeding the mixer

do {
  section("MicStallWatch stays quiet while audio keeps arriving")
  var watch = MicStallWatch(stallTicks: 3, maxRestarts: 2)
  check(
    watch.observe(framesWritten: 0, isRunning: true, isPaused: false) == .keepGoing,
    "the first tick only remembers where the file stands")
  var frames: Int64 = 0
  var quiet = true
  for _ in 0..<10 {
    frames += 4800
    if watch.observe(framesWritten: frames, isRunning: true, isPaused: false) != .keepGoing {
      quiet = false
    }
  }
  check(quiet, "a growing file never asks for anything")
}

do {
  section("MicStallWatch asks for a mic restart when the file stops growing")
  var watch = MicStallWatch(stallTicks: 3, maxRestarts: 2)
  let frozen: Int64 = 4800
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .keepGoing,
    "one quiet second is not a stall")
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .keepGoing,
    "two are not either")
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .restartMic,
    "three seconds without a single frame means the microphone is gone")
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .keepGoing,
    "the restart gets time to take effect before we judge it")
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .restartMic,
    "a still-dead microphone is restarted a second time")
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .warnUser,
    "when the restarts are used up, tell the user instead of losing the meeting")
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .keepGoing,
    "and warn only once, not every three seconds")
}

do {
  section("MicStallWatch leaves a paused or stopped recording alone")
  var watch = MicStallWatch(stallTicks: 3, maxRestarts: 2)
  let frozen: Int64 = 4800
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  var quiet = true
  for _ in 0..<10 {
    if watch.observe(framesWritten: frozen, isRunning: true, isPaused: true) != .keepGoing {
      quiet = false
    }
  }
  check(quiet, "a pause writes no frames on purpose, so it is never a stall")
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .keepGoing,
    "and resuming starts the count from zero")
  _ = watch.observe(framesWritten: frozen, isRunning: true, isPaused: false)
  check(
    watch.observe(framesWritten: frozen, isRunning: true, isPaused: false) == .restartMic,
    "so a real stall after the pause still takes three seconds")

  var stopped = MicStallWatch(stallTicks: 3, maxRestarts: 2)
  quiet = true
  for _ in 0..<10 {
    if stopped.observe(framesWritten: 0, isRunning: false, isPaused: false) != .keepGoing {
      quiet = false
    }
  }
  check(quiet, "no recording, nothing to watch")
}

do {
  section("MicStallWatch forgives a microphone that comes back")
  var watch = MicStallWatch(stallTicks: 3, maxRestarts: 2)
  var frames: Int64 = 4800
  _ = watch.observe(framesWritten: frames, isRunning: true, isPaused: false)
  _ = watch.observe(framesWritten: frames, isRunning: true, isPaused: false)
  _ = watch.observe(framesWritten: frames, isRunning: true, isPaused: false)
  check(
    watch.observe(framesWritten: frames, isRunning: true, isPaused: false) == .restartMic,
    "the stall is reported")
  frames += 4800
  check(
    watch.observe(framesWritten: frames, isRunning: true, isPaused: false) == .keepGoing,
    "one arriving frame says the restart worked")

  // The budget is restored, so a second, unrelated stall later in the same
  // meeting gets its own two attempts rather than going straight to a warning.
  for _ in 0..<2 {
    _ = watch.observe(framesWritten: frames, isRunning: true, isPaused: false)
  }
  check(
    watch.observe(framesWritten: frames, isRunning: true, isPaused: false) == .restartMic,
    "a later stall is restarted again")
  for _ in 0..<2 {
    _ = watch.observe(framesWritten: frames, isRunning: true, isPaused: false)
  }
  check(
    watch.observe(framesWritten: frames, isRunning: true, isPaused: false) == .restartMic,
    "and again, because the budget was restored in full")
  for _ in 0..<2 {
    _ = watch.observe(framesWritten: frames, isRunning: true, isPaused: false)
  }
  check(
    watch.observe(framesWritten: frames, isRunning: true, isPaused: false) == .warnUser,
    "and only warns after the full budget is spent again")
}

// MARK: - ChannelSilenceWatch: which half of the mix went quiet, and when

do {
  section("ChannelSilenceWatch reports the first audio on each channel")
  var watch = ChannelSilenceWatch(silenceRMS: 0.001, silenceTicks: 3)
  check(
    watch.observe(micRMS: 0, systemRMS: 0) == [],
    "a recording that has not started making sound yet says nothing")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0) == [.micReturned],
    "the microphone speaking up is worth one line in the log")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0) == [],
    "and is not repeated every second")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.05) == [.systemReturned],
    "the two channels are tracked apart")
}

do {
  section("ChannelSilenceWatch reports a channel that dies")
  var watch = ChannelSilenceWatch(silenceRMS: 0.001, silenceTicks: 3)
  _ = watch.observe(micRMS: 0.05, systemRMS: 0.05)
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.0000001) == [],
    "one quiet second is not a dead channel")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.0000001) == [],
    "two are not either")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.0000001) == [.systemWentSilent],
    "three seconds of nothing from the system tap is")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.0000001) == [],
    "reported once, not every second after that")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.05) == [.systemReturned],
    "and the channel coming back is reported too")
}

do {
  section("ChannelSilenceWatch ignores the gaps between words")
  var watch = ChannelSilenceWatch(silenceRMS: 0.001, silenceTicks: 3)
  _ = watch.observe(micRMS: 0.05, systemRMS: 0)
  check(watch.observe(micRMS: 0.0000001, systemRMS: 0) == [], "a breath is not a fault")
  check(watch.observe(micRMS: 0.0000001, systemRMS: 0) == [], "nor is a pause")
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0) == [],
    "speaking again clears it without a word in the log")
  check(
    watch.observe(micRMS: 0.0000001, systemRMS: 0) == [],
    "and the count starts over, so the next pause is judged on its own")
  check(watch.observe(micRMS: 0.0000001, systemRMS: 0) == [], "still counting")
  check(
    watch.observe(micRMS: 0.0000001, systemRMS: 0) == [.micWentSilent],
    "only a real stretch of silence is reported")
}

do {
  section("ChannelSilenceWatch can report both channels at once")
  var watch = ChannelSilenceWatch(silenceRMS: 0.001, silenceTicks: 1)
  check(
    watch.observe(micRMS: 0.05, systemRMS: 0.05) == [.micReturned, .systemReturned],
    "both channels waking together are both reported, mic first")
  check(
    watch.observe(micRMS: 0.0000001, systemRMS: 0.0000001)
      == [.micWentSilent, .systemWentSilent],
    "and both dying together too")

  watch.reset()
  check(
    watch.observe(micRMS: 0.0000001, systemRMS: 0.0000001) == [],
    "after a reset the watch is back to knowing nothing")
}

do {
  section("DefaultOutputDeviceWatch rebuilds when a headset changes profile")
  var watch = DefaultOutputDeviceWatch()
  _ = watch.shouldRebuild(observed: 55, sampleRate: 44100, isCapturing: true)
  check(watch.boundSampleRate == 44100, "the rate the tap was built against is remembered")
  check(
    !watch.shouldRebuild(observed: 55, sampleRate: 44100, isCapturing: true),
    "the same device at the same rate changes nothing")
  check(
    watch.shouldRebuild(observed: 55, sampleRate: 16000, isCapturing: true),
    "the same device dropping to the SCO rate is a new stream, so rebuild")
  check(watch.boundSampleRate == 16000, "and the tap now belongs to that rate")
  check(
    !watch.shouldRebuild(observed: 55, sampleRate: 16000, isCapturing: true),
    "so the follow-up notification is quiet")
  check(
    watch.shouldRebuild(observed: 55, sampleRate: 44100, isCapturing: true),
    "going back to A2DP rebuilds again")
}

do {
  section("DefaultOutputDeviceWatch keeps its nerve on a bad rate reading")
  var watch = DefaultOutputDeviceWatch()
  _ = watch.shouldRebuild(observed: 55, sampleRate: 44100, isCapturing: true)
  check(
    !watch.shouldRebuild(observed: 55, sampleRate: nil, isCapturing: true),
    "a rate that cannot be read is no reason to tear down a working tap")
  check(
    !watch.shouldRebuild(observed: 55, sampleRate: 0, isCapturing: true),
    "and neither is a zero rate")
  check(watch.boundSampleRate == 44100, "the remembered rate survived the bad readings")
  check(
    watch.shouldRebuild(observed: 55, sampleRate: 16000, isCapturing: true),
    "so a real profile switch is still caught afterwards")
}

do {
  section("DefaultOutputDeviceWatch treats a moved device as the bigger change")
  var watch = DefaultOutputDeviceWatch()
  _ = watch.shouldRebuild(observed: 55, sampleRate: 44100, isCapturing: true)
  check(
    watch.shouldRebuild(observed: 71, sampleRate: 48000, isCapturing: true),
    "switching to another device rebuilds")
  check(watch.boundSampleRate == 48000, "and the new device's rate is what we now compare against")
  check(
    !watch.shouldRebuild(observed: 71, sampleRate: 48000, isCapturing: true),
    "with no second rebuild for the rate that came with it")
  check(
    !watch.shouldRebuild(observed: 71, sampleRate: 16000, isCapturing: false),
    "and nothing at all happens when no recording is running")
  check(watch.boundSampleRate == 48000, "the binding is left alone")
}

// MARK: - KeychainStatus: an empty box and a locked box are not the same thing

do {
  section("KeychainStatus tells a missing key from a refused one")
  check(KeychainStatus.outcome(errSecSuccess) == .found, "a key that was read is found")
  check(
    KeychainStatus.outcome(errSecItemNotFound) == .missing,
    "nothing stored means the user has to type one in")
  check(
    KeychainStatus.outcome(errSecAuthFailed) == .denied,
    "a refused read is not the same as an empty Keychain")
  check(
    KeychainStatus.outcome(errSecInteractionNotAllowed) == .denied,
    "and neither is one that could not ask the user")
  check(
    KeychainStatus.outcome(errSecUserCanceled) == .denied,
    "nor one the user dismissed")
  check(
    KeychainStatus.outcome(OSStatus(-12345)) == .failed(-12345),
    "anything else is reported with its number so it can be looked up")
}

do {
  section("KeychainStatus explains itself in the log")
  check(
    KeychainStatus.describe(errSecItemNotFound).contains("no key"),
    "a missing key says so plainly")
  let denied = KeychainStatus.describe(errSecAuthFailed)
  check(denied.contains("refused"), "a refused read says the key is still there")
  check(denied.contains("-25293"), "and carries the status for looking up")
  check(
    KeychainStatus.describe(OSStatus(-12345)).contains("-12345"),
    "an unknown status is reported by number rather than guessed at")
}

// MARK: - Cards: the sidecar lives beside the audio

do {
  section("URLPaths maps any source to one .cards.json")
  let audio = URL(fileURLWithPath: "/Users/x/Recordings/meeting_x.m4a")
  let expected = URL(fileURLWithPath: "/Users/x/Recordings/meeting_x.cards.json")
  check(audio.cardsURL == expected, "audio maps to .cards.json")
  check(audio.liveTranscriptURL.cardsURL == expected,
        "the live draft maps to the same cards file")
  check(audio.diarizedTranscriptURL.cardsURL == expected,
        "the accurate transcript maps to the same cards file")
  check(audio.cardsURL.cardsURL == expected, "mapping the cards file again is a no-op")
  check(audio.cardsURL.notesURL == audio.notesURL,
        "the cards file maps back to the same notes file")
  check(audio.notesURL.cardsURL == expected, "and the notes file maps to the cards file")
}

do {
  section("RecordingFiles counts the cards file as part of the recording")
  let dir = makeRecordingFolder()
  defer { try? FileManager.default.removeItem(at: dir) }
  try! Data("{}".utf8).write(to: dir.appendingPathComponent("meeting_a.cards.json"))

  let fromAudio = RecordingFiles.all(for: dir.appendingPathComponent("meeting_a.m4a"))
  check(fromAudio.map(\.lastPathComponent).contains("meeting_a.cards.json"),
        "the cards file is swept in from the audio")
  let fromCards = RecordingFiles.all(for: dir.appendingPathComponent("meeting_a.cards.json"))
  check(fromCards.map(\.lastPathComponent).sorted() == fromAudio.map(\.lastPathComponent).sorted(),
        "starting from the cards file gives the same set")
}

// MARK: - Evidence: a card must point at words that were actually said

/// Draft segments the way the live tier produces them, confirmed unless said otherwise.
private func seg(_ t: Double, _ text: String, you: Bool = false) -> LiveSegment {
  LiveSegment(speaker: you ? .you : .others, startSeconds: t, text: text, isConfirmed: true)
}

do {
  section("Evidence tokens keep Swedish words and drop the noise")
  let tokens = Evidence.tokens("Vi bestämde att Postgres är rätt, inte SQLite – på måndag!")
  check(!tokens.contains("vi"), "two-letter words carry no evidence and are dropped")
  check(tokens.contains("att"), "three-letter words stay: the cut is below three")
  check(tokens.contains("bestämde"), "a Swedish verb with ä survives")
  check(tokens.contains("måndag"), "å survives as well")
  check(tokens.contains("postgres") && tokens.contains("sqlite"), "case is folded")
  check(!tokens.contains { $0.contains(",") || $0.contains("!") }, "punctuation never becomes a token")
}

do {
  section("Evidence locates a verbatim span across case and punctuation")
  let index = EvidenceIndex(segments: [
    seg(10, "okej då kör vi på det", you: true),
    seg(15, "vi bestämde postgres inte sqlite för databasen"),
    seg(20, "och Anna tar leveransen till fredag"),
  ])
  let hit = Evidence.locate(span: "Vi bestämde Postgres, inte SQLite.", in: index)
  check(hit != nil, "the span is found")
  check(hit?.startSeconds == 15, "and carries the media clock of the segment it sits in")
  check(hit?.firstSegment == 1 && hit?.lastSegment == 1, "the hit names the segment range")

  let across = Evidence.locate(span: "för databasen och Anna tar", in: index)
  check(across?.startSeconds == 15, "a span across two segments reports the first one")
  check(across?.lastSegment == 2, "and ends in the second")

  check(Evidence.locate(span: "vi använder MongoDB istället", in: index) == nil,
        "a span that was never said is not found")
  check(Evidence.locate(span: "Anna tar", in: index) == nil,
        "a span with fewer than three real words is too easy to hit by chance")
}

do {
  section("Evidence tolerates one wrong word in five, in order, but no more")
  let index = EvidenceIndex(segments: [
    seg(30, "leveransen flyttas till nästa sprint eftersom testmiljön ligger nere"),
  ])
  check(Evidence.locate(span: "leveransen flyttas till nästa vecka eftersom", in: index) != nil,
        "four of five words in order is accepted (the draft misheard one)")
  check(Evidence.locate(span: "leveransen flyttas till förra veckan igen", in: index) == nil,
        "three of five is rejected")
  check(Evidence.locate(span: "eftersom nästa sprint flyttas leveransen", in: index) == nil,
        "the same words in another order are not the same evidence")
}

// MARK: - Cards: what the feed shows, and in which order

/// A card with sensible defaults, so a check names only what it is about.
private func card(
  _ id: String, _ kind: CardKind, _ text: String = "text",
  status: CardStatus = .confirmed, first: Int = 1, last: Int = 1,
  startSeconds: Double? = nil, owner: String? = nil
) -> Card {
  Card(
    id: id, kind: kind, text: text, owner: owner, due: nil,
    evidence: ["\(text) evidence"], startSeconds: startSeconds, status: status,
    firstSeenPass: first, lastSeenPass: last,
    createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
}

do {
  section("CardDeck shows only confirmed, current cards")
  let deck = CardDeck(cards: [
    card("a", .decision, status: .provisional),
    card("b", .action),
    card("c", .risk, status: .superseded(by: "d")),
    card("d", .risk),
  ], pass: 3)
  check(deck.visible.map(\.id) == ["b", "d"],
        "a provisional card and a superseded card stay out of the feed")
  check(deck.cards.count == 4, "but both are still in the deck, so the file keeps the history")
  check(deck.card(idPrefix: "d")?.id == "d", "a card is found by id prefix")
  check(deck.card(idPrefix: "zz") == nil, "and an unknown prefix finds nothing")
}

do {
  section("CardDeck pins blockers first, then newest first")
  let deck = CardDeck(cards: [
    card("old-decision", .decision, first: 1, last: 1),
    card("new-decision", .decision, first: 2, last: 4),
    card("blocker", .blocker, first: 1, last: 1),
    card("tie-b", .action, first: 3, last: 4),
    card("tie-a", .action, first: 3, last: 4),
    card("younger-tie", .action, first: 4, last: 4),
  ], pass: 4)
  check(deck.visible.first?.id == "blocker", "an old blocker still sits on top")
  check(deck.visible.map(\.id) == ["blocker", "younger-tie", "tie-a", "tie-b", "new-decision", "old-decision"],
        "then by last seen, then by first seen, then by id, so the feed never reshuffles")
}

do {
  section("CardDeck round-trips through JSON, superseded chain and all")
  let deck = CardDeck(cards: [
    card("a", .decision, "Postgres", status: .superseded(by: "b"), startSeconds: 12.5),
    card("b", .decision, "SQLite", owner: nil),
    card("c", .blocker, "Test env down", status: .provisional, startSeconds: nil),
  ], pass: 7)
  let data = try! JSONEncoder().encode(deck)
  let back = try! JSONDecoder().decode(CardDeck.self, from: data)
  check(back == deck, "every field survives, including the optional ones left nil")
  check(back.version == CardDeck.currentVersion, "the file carries a version for later migrations")
  let json = String(decoding: data, as: UTF8.self)
  check(json.contains("\"superseded\"") && json.contains("\"by\":\"b\""),
        "the status is readable JSON, not an opaque enum encoding")
}

await runStructuredClientTests()

runCardsTests()

await runCleanupTests()

await runSpeakerStatsTests()

runMeetingLibraryTests()

runHandoffTests()

runWelcomeTests()

runNotesAvailabilityTests()

runPanelStatusTests()

runPlaybackStateTests()

runMeetingDetailRulesTests()

runLibraryPolishTests()

runAppVersionTests()

runStartFailureTests()

runCaptureNeverHeardTests()

runMicLevelTests()

runTranscribeAgainTests()

runAudioImportTests()
// MARK: - Summary

Log.directoryOverride = nil
print("\n\(checks - failures)/\(checks) checks passed.")
if failures > 0 {
  print("❌ \(failures) failure(s).")
  exit(1)
}
print("✅ All tests passed.")
