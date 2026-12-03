import Foundation
import RecordMeetingCore

/// Steps 7-8 of the live-cards plan: `ClaudeCodeClient.completeStructured` and
/// `SummaryPreferences`'s `LiveNoteMode` / `SegmentWindow`. Kept in its own
/// file (rather than main.swift) because another agent edits main.swift for
/// the rest of the plan in parallel.
func runStructuredClientTests() async {

  // MARK: - ClaudeCodeClient.printArguments(jsonSchema:)

  do {
    section("printArguments appends --json-schema only when given a schema")
    let schema = #"{"type":"object"}"#
    let withSchema = ClaudeCodeClient.printArguments(
      model: "sonnet", systemPrompt: "SYS", jsonSchema: schema)
    let withoutSchema = ClaudeCodeClient.printArguments(model: "sonnet", systemPrompt: "SYS")

    guard let flagIndex = withSchema.firstIndex(of: "--json-schema") else {
      check(false, "--json-schema is present when a schema is given")
      return
    }
    check(flagIndex == withSchema.count - 2, "--json-schema is the second-to-last argument")
    check(withSchema.last == schema, "the schema string follows the flag exactly")

    let stripped = Array(withSchema.dropLast(2))
    check(stripped == withoutSchema,
          "removing --json-schema and the schema gives exactly the no-schema argv")
    check(!withoutSchema.contains("--json-schema"), "no schema means no --json-schema flag")
    check(!withSchema.contains("PROMPT"), "the prompt itself never appears in argv")
  }

  // MARK: - completeStructured: structured_output present

  do {
    section("completeStructured returns the re-serialised structured_output object")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(
        status: 0,
        stdout: ##"{"result":"ignored","is_error":false,"structured_output":{"items":[{"kind":"blocker"}]}}"##,
        stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      let out = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "PROMPT BODY", schema: #"{"type":"object"}"#)
      guard let data = out.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = obj["items"] as? [[String: Any]]
      else {
        check(false, "expected the returned string to parse back into the structured_output shape")
        return
      }
      check(items.first?["kind"] as? String == "blocker",
            "items[0].kind survives the round trip through structured_output")
      check(!out.contains("ignored"), "the result field is not used when structured_output is present")
    } catch {
      check(false, "expected completeStructured to succeed, got \(error.localizedDescription)")
    }
  }

  // MARK: - completeStructured: no structured_output, falls back to result

  do {
    section("completeStructured falls back to the result field when structured_output is absent")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(
        status: 0,
        stdout: #"{"result":"{\"items\":[]}","is_error":false}"#,
        stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      let out = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "P", schema: #"{"type":"object"}"#)
      check(out == #"{"items":[]}"#, "falls back to the raw result text")
    } catch {
      check(false, "expected completeStructured to succeed, got \(error.localizedDescription)")
    }
  }

  // MARK: - completeStructured: null structured_output also falls back

  do {
    section("completeStructured treats a null structured_output as absent")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(
        status: 0,
        stdout: #"{"result":"fallback text","is_error":false,"structured_output":null}"#,
        stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      let out = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "P", schema: #"{"type":"object"}"#)
      check(out == "fallback text", "a null structured_output is not mistaken for a present one")
    } catch {
      check(false, "expected completeStructured to succeed, got \(error.localizedDescription)")
    }
  }

  // MARK: - completeStructured: an empty result does not throw when structured_output carries content

  do {
    section("completeStructured succeeds on an empty result when structured_output is present")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(
        status: 0,
        stdout: #"{"result":"","is_error":false,"structured_output":{"items":[]}}"#,
        stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      let out = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "P", schema: #"{"type":"object"}"#)
      guard let data = out.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = obj["items"] as? [[String: Any]]
      else {
        check(false, "expected the returned string to parse to an object with an items array")
        return
      }
      check(items.isEmpty, "an empty result does not stop a present structured_output from returning")
    } catch {
      check(false, "expected completeStructured to succeed on an empty result, got \(error.localizedDescription)")
    }
  }

  // MARK: - completeStructured: an empty result with no structured_output still throws

  do {
    section("completeStructured throws when neither structured_output nor result carry anything")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(status: 0, stdout: #"{"result":"","is_error":false}"#, stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      _ = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "P", schema: #"{"type":"object"}"#)
      check(false, "expected completeStructured to throw")
    } catch {
      check(!error.localizedDescription.isEmpty,
            "an empty result with no structured_output is still an error")
    }
  }

  // MARK: - completeStructured: stdin, argv and environment

  do {
    section("completeStructured sends the prompt, schema argv and hermetic environment")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(status: 0, stdout: #"{"result":"ok","is_error":false}"#, stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    let schema = #"{"type":"object","properties":{}}"#
    _ = try? await client.completeStructured(
      systemPrompt: "SYS", prompt: "PROMPT BODY", schema: schema)

    check(runner.lastStdin == "PROMPT BODY", "the prompt goes on stdin, never in argv")
    check(runner.lastArguments
          == ClaudeCodeClient.printArguments(model: "sonnet", systemPrompt: "SYS", jsonSchema: schema),
          "the arguments come from printArguments(..., jsonSchema:)")
    let env = runner.invocations.last?.environment
    check(env?["USER"] != nil, "the child environment carries USER")
    check(env?["CLAUDE_CONFIG_DIR"] != nil, "the child environment carries CLAUDE_CONFIG_DIR")
  }

  // MARK: - completeStructured: errors behave like complete()

  do {
    section("completeStructured throws the CLI's message when is_error is set")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(
        status: 0,
        stdout: #"{"result":"Not logged in · Please run /login","is_error":true}"#,
        stderr: "")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      _ = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "P", schema: #"{"type":"object"}"#)
      check(false, "expected completeStructured to throw")
    } catch {
      check(error.localizedDescription.contains("Not logged in"),
            "the thrown error carries the CLI's own wording")
    }
  }

  do {
    section("completeStructured throws on a non-zero exit")
    let runner = StubCommandRunner()
    runner.handler = { _ in
      CommandResult(status: 127, stdout: "", stderr: "claude: command not found")
    }
    let client = ClaudeCodeClient(
      executable: URL(fileURLWithPath: "/usr/bin/true"), model: "sonnet", runner: runner)
    do {
      _ = try await client.completeStructured(
        systemPrompt: "SYS", prompt: "P", schema: #"{"type":"object"}"#)
      check(false, "expected completeStructured to throw")
    } catch {
      check(error.localizedDescription.contains("command not found"),
            "the thrown error carries stderr")
    }
  }

  // MARK: - SummaryPreferences.LiveNoteMode

  do {
    section("LiveNoteMode reads off when nothing is set")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    check(SummaryPreferences.liveNoteMode(suite) == .off, "nothing set means off")
  }

  do {
    section("LiveNoteMode migrates the old rolling-notes bool")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    SummaryPreferences.setRollingNotes(true, in: suite)
    check(SummaryPreferences.liveNoteMode(suite) == .notes,
          "old bool true, no new key, reads as .notes")
  }

  do {
    section("LiveNoteMode migration is one-way")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    SummaryPreferences.setRollingNotes(true, in: suite)
    SummaryPreferences.setLiveNoteMode(.off, in: suite)
    check(SummaryPreferences.liveNoteMode(suite) == .off,
          "once the new key is written, it always wins over the old bool")
  }

  do {
    section("LiveNoteMode treats an invalid stored value as off")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    suite.set("bogus", forKey: "liveNoteMode")
    check(SummaryPreferences.liveNoteMode(suite) == .off, "an unrecognised raw value falls back to off")
  }

  do {
    section("setLiveNoteMode persists and rollingNotes() agrees")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    SummaryPreferences.setLiveNoteMode(.cards, in: suite)
    check(SummaryPreferences.liveNoteMode(suite) == .cards, "cards mode persists")
    check(SummaryPreferences.rollingNotes(suite) == false, "rollingNotes() is false while mode is cards")
  }

  // MARK: - LiveTierSwitch: a mode change while recording applies at once

  do {
    section("LiveTierSwitch does nothing when no recording is running")
    check(LiveTierSwitch.plan(running: .off, requested: .cards, isRecording: false, hasLiveDraft: true) == nil,
          "no recording: the next recording reads the mode at start")
  }

  do {
    section("LiveTierSwitch does nothing without a live draft to read")
    check(LiveTierSwitch.plan(running: .off, requested: .cards, isRecording: true, hasLiveDraft: false) == nil,
          "no live draft: there is nothing for a tier to read")
  }

  do {
    section("LiveTierSwitch does nothing when the requested tier already runs")
    check(LiveTierSwitch.plan(running: .cards, requested: .cards, isRecording: true, hasLiveDraft: true) == nil,
          "same mode: a restart would throw the deck away")
    check(LiveTierSwitch.plan(running: .off, requested: .off, isRecording: true, hasLiveDraft: true) == nil,
          "off to off is nothing")
  }

  do {
    section("LiveTierSwitch starts cards mid-recording when nothing ran")
    let plan = LiveTierSwitch.plan(running: .off, requested: .cards, isRecording: true, hasLiveDraft: true)
    check(plan == LiveTierSwitch(stop: nil, start: .cards), "off -> cards starts cards, stops nothing")
  }

  do {
    section("LiveTierSwitch swaps one tier for the other")
    let plan = LiveTierSwitch.plan(running: .notes, requested: .cards, isRecording: true, hasLiveDraft: true)
    check(plan == LiveTierSwitch(stop: .notes, start: .cards), "notes -> cards stops notes, starts cards")
  }

  do {
    section("LiveTierSwitch stops the running tier when switched off")
    let plan = LiveTierSwitch.plan(running: .cards, requested: .off, isRecording: true, hasLiveDraft: true)
    check(plan == LiveTierSwitch(stop: .cards, start: nil), "cards -> off stops cards, starts nothing")
  }

  do {
    section("setRollingNotes(true) gives .notes")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    SummaryPreferences.setRollingNotes(true, in: suite)
    check(SummaryPreferences.liveNoteMode(suite) == .notes, "the old setter now writes .notes")
    check(SummaryPreferences.rollingNotes(suite), "and rollingNotes() reports true again")
    SummaryPreferences.setRollingNotes(false, in: suite)
    check(SummaryPreferences.liveNoteMode(suite) == .off, "setRollingNotes(false) writes .off")
  }

  // MARK: - SegmentWindow

  func seg(_ n: Int, confirmed: Bool = true, speaker: LiveSpeaker = .others) -> LiveSegment {
    LiveSegment(speaker: speaker, startSeconds: Double(n), text: "segment \(n) text here", isConfirmed: confirmed)
  }

  do {
    section("SegmentWindow.next is nil when the unsent text is under the minimum")
    let segments = [seg(0)]
    let window = SegmentWindow.next(in: segments, sent: 0, minimumCharacters: 10_000)
    check(window == nil, "too little unsent text produces no window")
  }

  do {
    section("SegmentWindow.next returns the overlap plus unsent segments")
    let segments = (0..<8).map { seg($0) }
    guard let window = SegmentWindow.next(in: segments, sent: 6, minimumCharacters: 1) else {
      check(false, "expected a window")
      return
    }
    check(window.segments.map(\.startSeconds) == [2, 3, 4, 5, 6, 7],
          "marker 6 with overlap 4 gives segments 2..<8")
    check(window.nextMarker == 8, "the marker advances to the count of confirmed segments")
  }

  do {
    section("SegmentWindow.next with marker 0 returns everything")
    let segments = (0..<5).map { seg($0) }
    guard let window = SegmentWindow.next(in: segments, sent: 0, minimumCharacters: 1) else {
      check(false, "expected a window")
      return
    }
    check(window.segments.map(\.startSeconds) == [0, 1, 2, 3, 4], "all confirmed segments come back")
    check(window.nextMarker == 5, "marker advances to the full count")
  }

  do {
    section("SegmentWindow.next restarts from 0 when the marker is past the end")
    let segments = (0..<3).map { seg($0) }
    guard let window = SegmentWindow.next(in: segments, sent: 99, minimumCharacters: 1) else {
      check(false, "expected a window")
      return
    }
    check(window.segments.map(\.startSeconds) == [0, 1, 2],
          "a marker past the end is treated as a restart, not an empty range")
    check(window.nextMarker == 3, "marker settles at the confirmed count")
  }

  do {
    section("SegmentWindow.next ignores unconfirmed segments")
    var segments = (0..<4).map { seg($0) }
    segments.append(seg(4, confirmed: false))
    segments.append(seg(5, confirmed: false))
    guard let window = SegmentWindow.next(in: segments, sent: 0, minimumCharacters: 1) else {
      check(false, "expected a window")
      return
    }
    check(window.segments.map(\.startSeconds) == [0, 1, 2, 3],
          "only confirmed segments are counted or returned")
    check(window.nextMarker == 4, "the marker tracks confirmed segments only")
  }

  do {
    section("SegmentWindow.text renders one [LABEL] HH:MM:SS line per segment")
    let segments = [
      LiveSegment(speaker: .you, startSeconds: 65, text: "hej", isConfirmed: true),
      LiveSegment(speaker: .others, startSeconds: 69, text: "ja", isConfirmed: true),
    ]
    check(SegmentWindow.text(of: segments) == "[YOU] 00:01:05  hej\n[OTHERS] 00:01:09  ja\n",
          "same line shape as LiveTranscript.fileText()")
  }
}
