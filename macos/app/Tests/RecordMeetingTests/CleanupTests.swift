import Foundation
import RecordMeetingCore

// Checks for the live-cleanup plan: CleanupGuard (the alignment/guard rules),
// CleanupPlan (what to send next), CleanupBatch (turning an answer into
// decisions), CleanupOverlay (rendering decisions over a transcript),
// CleanupSession (resume vs reset), CleanupPrompt (the two-placeholder
// render), and the preferences/PromptKind additions. Kept in its own file so
// a parallel change to main.swift does not conflict here; `runCleanupTests()`
// is called once from main.swift, mirroring `runCardsTests()`.

/// A confirmed segment with sensible defaults, so a check names only what it
/// is about. (Not `cardsTestCard` in CardsTests.swift - a different fixture
/// entirely.)
private func cleanupSegment(
  _ text: String, at startSeconds: Double = 0, speaker: LiveSpeaker = .you,
  isConfirmed: Bool = true
) -> LiveSegment {
  LiveSegment(speaker: speaker, startSeconds: startSeconds, text: text, isConfirmed: isConfirmed)
}

func runCleanupTests() async {
  // MARK: - CleanupGuard: the fixtures the probes measured

  do {
    section("CleanupGuard accepts the probe fixtures")
    check(
      CleanupGuard.accept(raw: "kubernetes klustret", cleaned: "Kubernetes-klustret")
        == "Kubernetes-klustret",
      "punctuation added around already-matching tokens is accepted")
    check(
      CleanupGuard.accept(raw: "publicerar dom", cleaned: "publicerar dem") == "publicerar dem",
      "dom -> dem is a near substitution (distance 1 <= floor(0.5*3)=1)")
    check(
      CleanupGuard.accept(raw: "ingenting", cleaned: "inget") == "inget",
      "ingenting -> inget is a near substitution (distance 4 <= floor(0.5*9)=4)")
    check(
      CleanupGuard.accept(
        raw: "hur fan ska man tänka på det där", cleaned: "Hur ska man tänka på det där?")
        == "Hur ska man tänka på det där?",
      "dropping the filler 'fan' is one deletion out of eight raw tokens")
    check(
      CleanupGuard.accept(raw: "apple walth", cleaned: "Apple Wallet") == "Apple Wallet",
      "walth -> wallet is a near substitution (distance 2 <= floor(0.5*6)=3)")
  }

  do {
    section("CleanupGuard rejects the probe fixtures")
    check(
      CleanupGuard.accept(raw: "problem med tieto", cleaned: "problem med information") == nil,
      "tieto -> information: different first letter, and far too different a length to be a "
        + "near substitution - the model quietly censoring/translating a name")
    check(CleanupGuard.accept(raw: "vi ses da", cleaned: "   ") == nil, "an empty cleaned line")
    check(
      CleanupGuard.accept(raw: "vi ses imorgon", cleaned: "Vi ses imorgon vi ses imorgon") == nil,
      "a doubled line: the second half has no raw tokens left to pair with, an insertion")
    check(CleanupGuard.accept(raw: "priset ar 123", cleaned: "Priset är 23") == nil, "123 -> 23")
    check(
      CleanupGuard.accept(raw: "vi möts klockan 5", cleaned: "Vi möts klockan 5, 5")
        == nil, "a number repeated that was only said once")
  }

  do {
    section("CleanupGuard: boundary cases")
    check(
      CleanupGuard.accept(raw: "abcdef ord", cleaned: "abcxyz ord") == "abcxyz ord",
      "an exactly-0.5 distance ratio (distance 3, longer 6, floor(0.5*6)=3) is inclusive")
    check(
      CleanupGuard.accept(raw: "a hej", cleaned: "a hej") == "a hej",
      "a one-character token matches only when equal")
    check(
      CleanupGuard.accept(raw: "a hej", cleaned: "b hej") == nil,
      "a one-character token is never a near substitution, even sharing nothing to compare")
    check(
      CleanupGuard.accept(raw: "ab hej", cleaned: "ac hej") == nil,
      "a two-character token is below the near-substitution length floor, so only equality counts")
    check(
      CleanupGuard.accept(raw: "... !!!", cleaned: "hello there") == nil,
      "a raw line with no tokens cannot pair with any cleaned token")
    check(
      CleanupGuard.accept(raw: "appstore", cleaned: "App Store") == "App Store",
      "a 1:2 merge counts as 0 deletions, not a doubled length - this is what the unit-based "
        + "deletion rule (rather than a word-count ratio) exists for")
  }

  // MARK: - CleanupPlan: what to send next

  do {
    section("CleanupPlan skips unconfirmed and empty segments, and holds the newest back")
    let segments = [
      cleanupSegment("first line", at: 0),
      cleanupSegment("not yet settled", at: 5, isConfirmed: false),
      cleanupSegment("   ", at: 8),
      cleanupSegment("newest line", at: 10),
    ]
    let batch = CleanupPlan.next(in: segments, decisions: [:], attempts: [:])
    check(batch?.lines == ["first line"], "unconfirmed, blank and the newest segment are all held back")
  }

  do {
    section("CleanupPlan sends the newest segment when includeNewest is set")
    let segments = [cleanupSegment("only line", at: 0)]
    let held = CleanupPlan.next(in: segments, decisions: [:], attempts: [:])
    check(held == nil, "with a single segment and includeNewest false, nothing is sent")
    let final = CleanupPlan.next(
      in: segments, decisions: [:], attempts: [:], includeNewest: true)
    check(final?.lines == ["only line"], "includeNewest reaches the held-back tail")
  }

  do {
    section("CleanupPlan re-sends a key whose stored raw text no longer matches")
    let key = CleanupKey(startSeconds: 0, speaker: .you)
    let segments = [cleanupSegment("rewritten text", at: 0), cleanupSegment("newest", at: 5)]
    let decisions: [CleanupKey: CleanupDecision] = [
      key: .cleaned(text: "Old cleaned text", from: "old raw text")
    ]
    let batch = CleanupPlan.next(in: segments, decisions: decisions, attempts: [:])
    check(batch?.keys == [key], "the segment was re-decoded since the decision was made")
    check(batch?.lines == ["rewritten text"], "the current text is sent, not the stale raw text")
  }

  do {
    section("CleanupPlan skips a key whose decision still matches the current text")
    let key = CleanupKey(startSeconds: 0, speaker: .you)
    let segments = [cleanupSegment("settled text", at: 0), cleanupSegment("newest", at: 5)]
    let decisions: [CleanupKey: CleanupDecision] = [
      key: .cleaned(text: "Settled text.", from: "settled text")
    ]
    let batch = CleanupPlan.next(in: segments, decisions: decisions, attempts: [:])
    check(batch == nil, "nothing left to do: the one eligible segment is already decided")
  }

  do {
    section("CleanupPlan honours the attempt limit")
    let key = CleanupKey(startSeconds: 0, speaker: .you)
    let segments = [cleanupSegment("stubborn line", at: 0), cleanupSegment("newest", at: 5)]
    let underLimit = CleanupPlan.next(
      in: segments, decisions: [:], attempts: [key: CleanupPlan.maxAttempts - 1])
    check(underLimit?.keys == [key], "one attempt short of the limit is still sent")
    let atLimit = CleanupPlan.next(
      in: segments, decisions: [:], attempts: [key: CleanupPlan.maxAttempts])
    check(atLimit == nil, "at the limit, with no decision recorded, the key is given up on")
  }

  do {
    section("CleanupPlan stops at maxLines")
    let segments =
      (0..<5).map { cleanupSegment("line \($0)", at: Double($0)) } + [cleanupSegment("newest", at: 100)]
    let batch = CleanupPlan.next(in: segments, decisions: [:], attempts: [:], maxLines: 2)
    check(batch?.lines == ["line 0", "line 1"], "at most maxLines lines are sent")
  }

  do {
    section("CleanupPlan stops at maxCharacters, but always sends at least one line")
    let segments = [
      cleanupSegment("short", at: 0),
      cleanupSegment("also short", at: 1),
      cleanupSegment("newest", at: 100),
    ]
    let batch = CleanupPlan.next(
      in: segments, decisions: [:], attempts: [:], maxCharacters: 8)
    check(batch?.lines == ["short"], "the second line would exceed the cap, so only the first is sent")

    let longFirst = [cleanupSegment(String(repeating: "x", count: 50), at: 0), cleanupSegment("newest", at: 100)]
    let stillOneLine = CleanupPlan.next(
      in: longFirst, decisions: [:], attempts: [:], maxCharacters: 8)
    check(stillOneLine?.lines.count == 1, "a single line over the cap is still sent, not skipped entirely")
  }

  do {
    section("CleanupPlan returns nil when there is nothing to do")
    check(CleanupPlan.next(in: [], decisions: [:], attempts: [:]) == nil, "no segments at all")
    check(
      CleanupPlan.next(
        in: [cleanupSegment("not confirmed", isConfirmed: false)], decisions: [:], attempts: [:])
        == nil, "only an unconfirmed segment")
  }

  // MARK: - CleanupBatch: turning an answer into decisions

  do {
    section("CleanupBatch discards the whole batch on a wrong line count")
    let batch = CleanupPlan.Batch(
      keys: [CleanupKey(startSeconds: 0, speaker: .you)], lines: ["one line"])
    let decisions = CleanupBatch.apply(batch: batch, answer: ["one", "two"])
    check(decisions.isEmpty, "a miscounted answer maps to no key, not a partial one")
  }

  do {
    section("CleanupBatch decides every key in a delivered batch")
    let goodKey = CleanupKey(startSeconds: 0, speaker: .you)
    let badKey = CleanupKey(startSeconds: 5, speaker: .others)
    let batch = CleanupPlan.Batch(
      keys: [goodKey, badKey], lines: ["publicerar dom", "problem med tieto"])
    let decisions = CleanupBatch.apply(
      batch: batch, answer: ["publicerar dem", "problem med information"])
    check(decisions.count == 2, "both keys got a decision")
    check(decisions[goodKey] == .cleaned(text: "publicerar dem", from: "publicerar dom"),
          "the guard-accepted line is recorded cleaned")
    check(decisions[badKey] == .rejected(from: "problem med tieto"),
          "the guard-rejected line is recorded rejected, keeping the raw")
  }

  do {
    section("CleanupBatch: a rejected decision overwrites an earlier accepted one for the same key")
    let key = CleanupKey(startSeconds: 0, speaker: .you)
    var decisions: [CleanupKey: CleanupDecision] = [
      key: .cleaned(text: "Publicerar dem.", from: "publicerar dom")
    ]
    // The segment was re-decoded; the model's second attempt on the new
    // text is guard-rejected this time.
    let batch = CleanupPlan.Batch(keys: [key], lines: ["problem med tieto"])
    let fresh = CleanupBatch.apply(batch: batch, answer: ["problem med information"])
    decisions.merge(fresh) { _, new in new }
    check(decisions[key] == .rejected(from: "problem med tieto"),
          "the old cleaned text cannot resurface once the key is rejected")
  }

  // MARK: - CleanupOverlay: decisions rendered over a transcript

  do {
    section("CleanupOverlay substitutes only where the stored raw text still matches")
    let key = CleanupKey(startSeconds: 0, speaker: .you)
    let decisions: [CleanupKey: CleanupDecision] = [
      key: .cleaned(text: "Cleaned.", from: "raw text")
    ]
    let matching = LiveTranscript(segments: [cleanupSegment("raw text", at: 0)])
    check(
      CleanupOverlay.apply(decisions, to: matching).segments.first?.text == "Cleaned.",
      "a segment whose text matches the decision's `from` is substituted")

    let rewritten = LiveTranscript(segments: [cleanupSegment("a different raw text now", at: 0)])
    check(
      CleanupOverlay.apply(decisions, to: rewritten).segments.first?.text
        == "a different raw text now",
      "a segment re-decoded since the decision was made is left as raw")
  }

  do {
    section("CleanupOverlay: two segments sharing a timestamp with different speakers get different decisions")
    let youKey = CleanupKey(startSeconds: 5, speaker: .you)
    let othersKey = CleanupKey(startSeconds: 5, speaker: .others)
    let decisions: [CleanupKey: CleanupDecision] = [
      youKey: .cleaned(text: "Your cleaned line.", from: "your raw line"),
      othersKey: .cleaned(text: "Their cleaned line.", from: "their raw line"),
    ]
    let transcript = LiveTranscript(segments: [
      cleanupSegment("your raw line", at: 5, speaker: .you),
      cleanupSegment("their raw line", at: 5, speaker: .others),
    ])
    let applied = CleanupOverlay.apply(decisions, to: transcript)
    check(applied.segments[0].text == "Your cleaned line.", "the YOU segment gets its own decision")
    check(applied.segments[1].text == "Their cleaned line.", "the OTHERS segment gets its own decision")
  }

  do {
    section("CleanupOverlay: a tail sharing a window's timestamp is not confused with it")
    // Best-effort identity (see CleanupKey): a window and a later tail can
    // land on the same (startSeconds, speaker) key. The `from` match, not
    // the key alone, is what keeps them apart.
    let key = CleanupKey(startSeconds: 10, speaker: .others)
    let decisions: [CleanupKey: CleanupDecision] = [
      key: .cleaned(text: "Window cleaned.", from: "window text")
    ]
    let transcript = LiveTranscript(segments: [
      cleanupSegment("window text", at: 10, speaker: .others),
      cleanupSegment("unrelated tail text", at: 10, speaker: .others),
    ])
    let applied = CleanupOverlay.apply(decisions, to: transcript)
    check(applied.segments[0].text == "Window cleaned.", "the window segment is substituted")
    check(
      applied.segments[1].text == "unrelated tail text",
      "the tail sharing its key is not touched, because its text does not match `from`")
  }

  do {
    section("CleanupOverlay.prune drops entries no segment matches")
    let stillThere = CleanupKey(startSeconds: 0, speaker: .you)
    let goneNow = CleanupKey(startSeconds: 99, speaker: .others)
    let decisions: [CleanupKey: CleanupDecision] = [
      stillThere: .cleaned(text: "Cleaned.", from: "raw"),
      goneNow: .rejected(from: "old raw"),
    ]
    let pruned = CleanupOverlay.prune(
      decisions, against: [cleanupSegment("raw", at: 0, speaker: .you)])
    check(pruned.count == 1 && pruned[stillThere] != nil, "the matching key survives")
    check(pruned[goneNow] == nil, "the key nothing points to any more is dropped")
  }

  // MARK: - CleanupSession.plan: resume vs reset

  do {
    section("CleanupSession.plan resumes on the same destination with work to keep")
    let url = URL(fileURLWithPath: "/tmp/meeting_a.m4a")
    check(
      CleanupSession.plan(current: url, requested: url, hasDecisions: true) == .resume,
      "toggling cleanup off and on keeps the decision map")
  }

  do {
    section("CleanupSession.plan resets on a different destination")
    let a = URL(fileURLWithPath: "/tmp/meeting_a.m4a")
    let b = URL(fileURLWithPath: "/tmp/meeting_b.m4a")
    check(
      CleanupSession.plan(current: a, requested: b, hasDecisions: true) == .reset,
      "a new recording does not inherit the previous one's decisions")
  }

  do {
    section("CleanupSession.plan resets with no prior destination")
    let url = URL(fileURLWithPath: "/tmp/meeting_a.m4a")
    check(
      CleanupSession.plan(current: nil, requested: url, hasDecisions: false) == .reset,
      "the very first start of a session has nothing to resume")
  }

  do {
    section("CleanupSession.plan: same destination with nothing decided yet is equivalent to a reset")
    let url = URL(fileURLWithPath: "/tmp/meeting_a.m4a")
    check(
      CleanupSession.plan(current: url, requested: url, hasDecisions: false) == .reset,
      "there is nothing to preserve, so it reads the same as starting clean")
  }

  // MARK: - CleanupPrompt: numbering and the two placeholders

  do {
    section("CleanupPrompt numbers the lines and substitutes both placeholders")
    let rendered = CleanupPrompt.render(
      template: PromptTemplate.defaultCleanupTemplate, language: "sv",
      lines: ["first line", "second line"])
    check(rendered.contains("Swedish"), "{{LANGUAGE}} became the language name")
    check(rendered.contains("1. first line"), "the first line is numbered 1.")
    check(rendered.contains("2. second line"), "the second line is numbered 2.")
    check(!rendered.contains(PromptTemplate.languagePlaceholder), "no placeholder left behind")
    check(!rendered.contains(PromptTemplate.textPlaceholder), "no placeholder left behind")
  }

  do {
    section("CleanupPrompt appends the lines when {{TEXT}} is absent but {{LANGUAGE}} is present")
    // The exact case PromptTemplate.render(template:values:) gets wrong: it
    // would substitute {{LANGUAGE}}, consider the template "handled", and
    // never append the transcript at all.
    let template = "Correct this {{LANGUAGE}} text please."
    let rendered = CleanupPrompt.render(template: template, language: "sv", lines: ["hej"])
    check(rendered.contains("Correct this Swedish text please."), "{{LANGUAGE}} is substituted")
    check(rendered.contains("1. hej"), "the numbered line is appended, not dropped")
    check(
      rendered == "Correct this Swedish text please.\n\n1. hej",
      "appended after exactly one blank line")
  }

  do {
    section("CleanupPrompt never includes the lines twice")
    let rendered = CleanupPrompt.render(
      template: PromptTemplate.defaultCleanupTemplate, language: nil, lines: ["only line"])
    let occurrences = rendered.components(separatedBy: "1. only line").count - 1
    check(occurrences == 1, "the numbered block appears exactly once")
    check(rendered.contains("spoken"), "a nil language reads as \"spoken\"")
  }

  // MARK: - LiveCleanupPreferences and PromptKind.liveCleanup

  do {
    section("LiveCleanupPreferences stores the enabled flag in an injected suite, off by default")
    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    check(LiveCleanupPreferences.isEnabled(suite) == false, "off by default")
    LiveCleanupPreferences.setEnabled(true, in: suite)
    check(LiveCleanupPreferences.isEnabled(suite), "the flag is stored")
    LiveCleanupPreferences.reset(suite)
    check(LiveCleanupPreferences.isEnabled(suite) == false, "reset returns it to off")
  }

  do {
    section("PromptKind.liveCleanup has its own storage key and required placeholders")
    check(PromptKind.allCases.count == 5, "the fifth prompt kind exists")
    check(
      PromptKind.liveCleanup.requiredPlaceholders
        == [PromptTemplate.textPlaceholder, PromptTemplate.languagePlaceholder],
      "it requires both placeholders, text first")
    check(
      PromptPreferences.missingPlaceholders(in: "no placeholders here", for: .liveCleanup)
        == [PromptTemplate.textPlaceholder, PromptTemplate.languagePlaceholder],
      "and both are reported missing when absent")

    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    PromptPreferences.set("MY CLEANUP PROMPT", for: .liveCleanup, in: suite)
    check(
      PromptPreferences.template(for: .liveCleanup, in: suite) == "MY CLEANUP PROMPT",
      "saving the cleanup prompt stores it")
    check(
      PromptPreferences.template(for: .liveCards, in: suite)
        == PromptPreferences.defaultTemplate(for: .liveCards),
      "and leaves the live-cards prompt's own key untouched")
  }

  do {
    section("PromptTemplate has the cleanup system prompt and default template")
    check(
      PromptTemplate.cleanupSystemPrompt.lowercased().contains("correct"),
      "the system prompt describes a rewriting task")
    check(
      PromptTemplate.defaultCleanupTemplate.contains(PromptTemplate.languagePlaceholder),
      "the default template includes {{LANGUAGE}}")
    check(
      PromptTemplate.defaultCleanupTemplate.contains(PromptTemplate.textPlaceholder),
      "and {{TEXT}}")
  }

  // MARK: - URLPaths: the raw sidecar

  do {
    section("liveRawTranscriptURL sits beside the live draft")
    let audio = URL(fileURLWithPath: "/Users/x/Recordings/meeting_20260908_090000.m4a")
    check(
      audio.liveRawTranscriptURL.lastPathComponent == "meeting_20260908_090000.live.raw.txt",
      "filename is *.live.raw.txt")
    check(
      audio.liveRawTranscriptURL != audio.liveTranscriptURL,
      "the raw sidecar never collides with the cleaned draft file")
  }

  // MARK: - StubTextRefiner driving CleanupPlan/CleanupBatch end to end
  //
  // Each scenario mimics one or more `LiveCleaner` ticks using only pure Core
  // pieces: ask `CleanupPlan` what to send, run it through the refiner, and
  // either fold a delivered answer into `decisions` or, on a thrown error,
  // bump `attempts` and give up on a key that just hit the limit - the
  // retry policy from the plan.

  do {
    section("End to end: a refusal three times running ends in .rejected")
    let key = CleanupKey(startSeconds: 0, speaker: .you)
    let segments = [cleanupSegment("stubborn line", at: 0), cleanupSegment("newest", at: 5)]
    var decisions: [CleanupKey: CleanupDecision] = [:]
    var attempts: [CleanupKey: Int] = [:]
    let refiner = StubTextRefiner()
    struct Refused: Error {}
    refiner.handler = { _ in throw Refused() }

    for attemptNumber in 1...CleanupPlan.maxAttempts {
      guard let batch = CleanupPlan.next(in: segments, decisions: decisions, attempts: attempts)
      else {
        check(false, "expected a batch on attempt \(attemptNumber)")
        continue
      }
      do {
        let answer = try await refiner.refine(
          lines: batch.lines, language: "sv", template: PromptTemplate.defaultCleanupTemplate)
        decisions.merge(CleanupBatch.apply(batch: batch, answer: answer)) { _, new in new }
      } catch {
        for k in batch.keys {
          attempts[k, default: 0] += 1
          if attempts[k]! >= CleanupPlan.maxAttempts {
            decisions[k] = .rejected(from: batch.lines[batch.keys.firstIndex(of: k)!])
          }
        }
      }
      if attemptNumber < CleanupPlan.maxAttempts {
        check(decisions[key] == nil, "no decision is recorded before the attempt limit is hit")
      }
    }
    check(refiner.invocations.count == CleanupPlan.maxAttempts, "the refiner was tried 3 times")
    check(
      decisions[key] == .rejected(from: "stubborn line"),
      "after 3 refusals the key is recorded rejected so it is never retried again")
    check(
      CleanupPlan.next(in: segments, decisions: decisions, attempts: attempts) == nil,
      "a fourth tick has nothing left to send: the only eligible segment is now decided")
  }

  do {
    section("End to end: a single thrown error leaves the decision map untouched")
    let segments = [cleanupSegment("some line", at: 0), cleanupSegment("newest", at: 5)]
    let decisions: [CleanupKey: CleanupDecision] = [:]
    var attempts: [CleanupKey: Int] = [:]
    let refiner = StubTextRefiner()
    struct Boom: Error {}
    refiner.handler = { _ in throw Boom() }

    guard let batch = CleanupPlan.next(in: segments, decisions: decisions, attempts: attempts) else {
      check(false, "expected a batch to send")
      return
    }
    do {
      _ = try await refiner.refine(
        lines: batch.lines, language: nil, template: PromptTemplate.defaultCleanupTemplate)
      check(false, "expected the stub to throw")
    } catch {
      for k in batch.keys { attempts[k, default: 0] += 1 }
    }
    check(decisions.isEmpty, "one thrown error records no decision at all")
    check(attempts.values.first == 1, "only the attempt count moved")
  }
}
