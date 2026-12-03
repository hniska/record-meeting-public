import Foundation
import RecordMeetingCore

// Checks for speaker talk time: the `.utterances.json` sidecar that
// AssemblyAIClient writes beside the transcript, its path mapping, and the
// pure SpeakerStats arithmetic. `runSpeakerStatsTests()` is called once from
// main.swift.

private func assemblyStub(utterances: [[String: Any]]) {
  StubURLProtocol.handler = { req in
    let path = req.url!.path
    func json(_ obj: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: obj) }
    let ok = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    if path.hasSuffix("/v2/upload") {
      return (ok, json(["upload_url": "https://cdn.example/audio"]))
    } else if path.hasSuffix("/v2/transcript") {
      return (ok, json(["id": "tid123"]))
    } else {
      return (ok, json(["status": "completed", "text": "x", "utterances": utterances]))
    }
  }
}

private func talk(_ speaker: String, _ start: Int, _ end: Int?) -> TimedUtterance {
  TimedUtterance(speaker: speaker, start: start, end: end, text: "t")
}

func runSpeakerStatsTests() async {
  do {
    section("utterancesURL maps every companion file to one sidecar")
    let audio = URL(fileURLWithPath: "/tmp/meeting_x.m4a")
    let expected = URL(fileURLWithPath: "/tmp/meeting_x.utterances.json")
    check(audio.utterancesURL == expected, "audio maps to .utterances.json")
    check(audio.diarizedTranscriptURL.utterancesURL == expected, "the transcript maps to the same file")
    check(audio.utterancesURL.utterancesURL == expected, "mapping the sidecar again is a no-op")
    check(audio.utterancesURL.notesURL == audio.notesURL, "the sidecar maps back to the recording's notes")
  }

  do {
    section("RecordingFiles includes the utterances sidecar")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    for name in ["meeting_a.m4a", "meeting_a.diarized.txt", "meeting_a.utterances.json"] {
      try! Data("x".utf8).write(to: dir.appendingPathComponent(name))
    }
    let names = RecordingFiles.all(for: dir.appendingPathComponent("meeting_a.utterances.json"))
      .map(\.lastPathComponent)
    check(names == ["meeting_a.diarized.txt", "meeting_a.m4a", "meeting_a.utterances.json"],
          "found from the sidecar itself, sidecar included")
  }

  do {
    section("AssemblyAIClient writes start/end timing to .utterances.json")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    resetLog(to: dir)
    assemblyStub(utterances: [
      ["speaker": "A", "start": 1000, "end": 2500, "text": "hello"],
      ["speaker": "B", "start": 3000, "end": 4000, "text": "hi"],
    ])
    defer { StubURLProtocol.handler = nil }
    let client = AssemblyAIClient(apiKey: "good", session: StubURLProtocol.session())
    let out = dir.appendingPathComponent("clip.diarized.txt")
    do {
      let audio = try makeAudioFile(in: dir)
      try await client.transcribe(audioURL: audio, language: "en", outputURL: out, progress: { _ in })
      let data = try Data(contentsOf: out.utterancesURL)
      let decoded = try JSONDecoder().decode([TimedUtterance].self, from: data)
      check(decoded == [
        TimedUtterance(speaker: "A", start: 1000, end: 2500, text: "hello"),
        TimedUtterance(speaker: "B", start: 3000, end: 4000, text: "hi"),
      ], "both utterances kept with their end times")
    } catch {
      check(false, "unexpected throw: \(error)")
    }
  }

  do {
    section("AssemblyAIClient tolerates utterances with no end")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    resetLog(to: dir)
    assemblyStub(utterances: [["speaker": "A", "start": 1000, "text": "hello"]])
    defer { StubURLProtocol.handler = nil }
    let client = AssemblyAIClient(apiKey: "good", session: StubURLProtocol.session())
    let out = dir.appendingPathComponent("clip.diarized.txt")
    do {
      let audio = try makeAudioFile(in: dir)
      try await client.transcribe(audioURL: audio, language: nil, outputURL: out, progress: { _ in })
      let transcript = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
      check(transcript == "[SPEAKER_A] 00:00:01  hello\n", "transcript still written")
      let decoded = try JSONDecoder().decode(
        [TimedUtterance].self, from: Data(contentsOf: out.utterancesURL))
      check(decoded.first?.end == nil, "end decodes as nil")
    } catch {
      check(false, "unexpected throw: \(error)")
    }
  }

  do {
    section("SpeakerStats.compute sums talk time, share and turns")
    let stats = SpeakerStats.compute([
      talk("A", 0, 3000),
      talk("A", 3000, 6000),   // same speaker again: same turn
      talk("B", 6000, 8000),
      talk("A", 8000, 9000),   // A's second turn
    ])
    check(stats.map(\.label) == ["A", "B"], "sorted by talk time, most first")
    check(stats.first?.seconds == 7, "A spoke 7 s")
    check(stats.last?.seconds == 2, "B spoke 2 s")
    check(abs((stats.first?.share ?? 0) - 7.0 / 9.0) < 1e-9, "A has 7/9 of the talk time")
    check(stats.first?.turns == 2, "A has two turns")
    check(stats.last?.turns == 1, "B has one turn")
  }

  do {
    section("SpeakerStats.compute handles missing, negative and empty input")
    check(SpeakerStats.compute([]).isEmpty, "empty input gives no rows")
    let stats = SpeakerStats.compute([talk("A", 5000, nil), talk("B", 5000, 4000)])
    check(stats.allSatisfy { $0.seconds == 0 }, "missing or negative end counts as 0")
    check(stats.allSatisfy { $0.share == 0 }, "no talk time gives a share of 0, not NaN")
    check(stats.map(\.turns) == [1, 1], "turns still counted")
  }

  do {
    section("SpeakerStats.estimate uses the next start as the end")
    let stats = SpeakerStats.estimate(starts: [
      (label: "A", startSeconds: 0),
      (label: "B", startSeconds: 10),
      (label: "A", startSeconds: 15),
      (label: "B", startSeconds: 20),  // last line: no end, counts 0
    ])
    check(stats.map(\.label) == ["A", "B"], "sorted by talk time")
    check(stats.first?.seconds == 15, "A: 10 s + 5 s")
    check(stats.last?.seconds == 5, "B: 5 s, last line counts 0")
    check(stats.first?.turns == 2 && stats.last?.turns == 2, "turns counted")
  }

  do {
    section("SpeakerStats.relabel takes names from the transcript by index")
    let raw = [talk("A", 0, 1000), talk("B", 1000, 2000)]
    let renamed = SpeakerStats.relabel(raw, with: ["Anna", "SPEAKER_B"])
    check(renamed.map(\.speaker) == ["Anna", "SPEAKER_B"], "matching count: labels replaced")
    check(renamed.map(\.start) == [0, 1000], "timing untouched")
    let mismatch = SpeakerStats.relabel(raw, with: ["Anna"])
    check(mismatch.map(\.speaker) == ["SPEAKER_A", "SPEAKER_B"],
          "count mismatch: falls back to the transcript's SPEAKER_ form")
  }
}
