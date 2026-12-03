import Foundation
import RecordMeetingCore

/// Cleans the live draft with the on-device model: fillers and false starts
/// removed, punctuation and capitals corrected.
///
/// Never mutates the draft — keeps a side map from a segment key to a
/// decision (cleaned text, or "rejected, keep raw") plus the raw text that
/// decision was made from. Every reader applies that map as an overlay
/// through `apply(to:)`; the raw draft stays the source of truth.
///
/// Modelled on `LiveCardExtractor`: same `Timer` on `RunLoop.main` in
/// `.common` mode, the same `isThinking` overlap guard, and the same
/// `Task.detached(priority: .utility)` split where only the merge hops back
/// to the main actor. Two corrections the plan calls out, so as not to copy
/// `LiveCardExtractor`'s mistakes: the `generation` check guards *every*
/// main-actor hop, including the error paths (`LiveCardExtractor` misses
/// that on its own), and a `Task.checkCancellation()` runs right after the
/// model call and before the merge — that, not `generation` alone, is what
/// stops a cancelled tick from racing the final pass, since a tick and the
/// final pass share one generation.
///
/// Nothing here may delay or fail a recording: every failure lands in this
/// object's own `lastErrorMessage`, never in `AppState.lastError`, which
/// `MenuContent` observes. `stop()` returns at once — see
/// `finish(segments:destination:)` for how the held-back tail still gets a
/// pass after teardown.
@MainActor
final class LiveCleaner: ObservableObject {
  @Published private(set) var decisions: [CleanupKey: CleanupDecision] = [:]
  /// True while a batch is in flight, so a slow tick is skipped rather than
  /// stacked on top of another.
  @Published private(set) var isThinking = false
  /// Set after a failed or unreadable batch, cleared by the next good one.
  /// Never surfaced to the user — no UI reads this, per CLAUDE.md's menu and
  /// "nothing may fail a recording" rules.
  @Published private(set) var lastErrorMessage: String?

  static let interval: TimeInterval = 4
  private static let tickTimeout: TimeInterval = 20
  private static let finishTimeout: TimeInterval = 8

  var isActive: Bool { timer != nil }

  private var attempts: [CleanupKey: Int] = [:]
  private var timer: Timer?
  private var task: Task<Void, Never>?
  /// Bumped by every `start()`. A result carrying an older generation is
  /// discarded, so a late batch from one recording can never touch the next.
  private var generation = 0
  private var source: (() -> [LiveSegment])?
  private var isPaused: (() -> Bool)?
  private var language: String?
  /// The recording's audio URL, like `LiveCardExtractor.destination` (mapped
  /// to `.cardsURL` there; mapped to `.liveTranscriptURL` here when writing).
  /// Fixed at `start()`, never re-read later: a rewrite must always land
  /// beside the recording that produced it.
  private var destination: URL?
  private var refiner: (any TextRefiner)?

  /// Starts ticking. Does nothing when the on-device model has no refiner to
  /// hand back — the caller (`AppState`) already checks availability before
  /// calling this, but it stays safe on its own.
  ///
  /// A `destination` equal to the one already running is a mid-recording
  /// resume (toggling cleanup off and on keeps the decisions already made);
  /// any other destination starts clean — see `CleanupSession.plan`.
  func start(
    source: @escaping () -> [LiveSegment], isPaused: @escaping () -> Bool,
    language: String?, destination: URL
  ) {
    stop()
    guard let refiner = CleanupRefinerFactory.make() else {
      Log.notice(.transcription, "Live cleanup is on but the on-device model is not available")
      return
    }

    let action = CleanupSession.plan(
      current: self.destination, requested: destination, hasDecisions: !decisions.isEmpty)
    self.refiner = refiner
    self.source = source
    self.isPaused = isPaused
    self.language = language
    self.destination = destination
    if action == .reset {
      decisions = [:]
      attempts = [:]
    }
    lastErrorMessage = nil
    generation += 1

    let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    Log.info(
      .transcription,
      "Live cleanup every \(Int(Self.interval))s\(action == .resume ? ", resuming" : "")")

    // Off the main actor, and not awaited: `start()` must return at once,
    // per CLAUDE.md's "nothing may delay a recording" rule.
    Task.detached(priority: .utility) {
      CleanupRefinerFactory.prewarm()
    }
  }

  /// Stops ticking and kills any in-flight batch. Returns at once — teardown
  /// must never wait for a model. `decisions`/`destination` are kept, so
  /// `finish(segments:destination:)` can still write and the reader window
  /// can still show cleaned text after the recording stops.
  func stop() {
    timer?.invalidate()
    timer = nil
    task?.cancel()
    task = nil
    isThinking = false
    source = nil
    isPaused = nil
  }

  /// One last pass over whatever was held back (the newest segment, never
  /// sent while ticks were running), run after `stop()` and after the live
  /// draft has been finalised. Returns the task so the caller can start it
  /// without awaiting it, or nil when there is nothing to do, no refiner was
  /// ever made, or `destination` does not match the cleaner that is actually
  /// running — a stopped-and-restarted cleaner (a new recording) must never
  /// let a stale final pass write to the new file.
  ///
  /// If it produces anything, rewrites `.live.txt` atomically off the main
  /// actor. Nothing downstream reads that file during the pass, so there is
  /// no consumer to synchronise with — unlike live cards, whose `summarize()`
  /// awaits `LiveCardExtractor.finish(segments:)`.
  func finish(segments: [LiveSegment], destination: URL) -> Task<Void, Never>? {
    guard let refiner, self.destination == destination else { return nil }
    guard
      let batch = CleanupPlan.next(
        in: segments, decisions: decisions, attempts: attempts, includeNewest: true)
    else { return nil }
    return runBatch(
      batch, refiner: refiner, destination: destination, timeout: Self.finishTimeout,
      finalSegments: segments)
  }

  /// Overlays `decisions` onto `transcript`. Pure passthrough to
  /// `CleanupOverlay.apply`, kept here so every caller touches only
  /// `LiveCleaner`.
  func apply(to transcript: LiveTranscript) -> LiveTranscript {
    CleanupOverlay.apply(decisions, to: transcript)
  }

  private func tick() {
    // A batch still running means the model is slower than the interval.
    // Skip rather than stacking a second one on top.
    guard !isThinking else {
      Log.notice(.transcription, "Live cleanup: previous batch still running, skipping this tick")
      return
    }
    guard isPaused?() != true else { return }
    guard let source, let refiner, let destination else { return }

    let segments = source()
    // Bounds the map across a long meeting: a key no segment matches any
    // more (a re-decode shifted the window start) can never be substituted
    // by `apply(to:)` anyway.
    decisions = CleanupOverlay.prune(decisions, against: segments)
    guard let batch = CleanupPlan.next(in: segments, decisions: decisions, attempts: attempts)
    else { return }
    _ = runBatch(batch, refiner: refiner, destination: destination, timeout: Self.tickTimeout)
  }

  /// Runs one batch and merges the answer. Decoding and the guard live in
  /// `CleanupBatch`/`CleanupGuard` (Core, tested); this only drives the
  /// timeout, the retry bookkeeping and, for the final pass, the file write.
  private func runBatch(
    _ batch: CleanupPlan.Batch, refiner: any TextRefiner, destination: URL, timeout: TimeInterval,
    finalSegments: [LiveSegment]? = nil
  ) -> Task<Void, Never> {
    let gen = generation
    let language = self.language
    let template = PromptPreferences.template(for: .liveCleanup)

    isThinking = true
    let newTask = Task.detached(priority: .utility) { [weak self] in
      defer {
        // A stale batch (an older generation) must not clear the current
        // batch's in-flight flag — that would let two batches run at once.
        Task { @MainActor [weak self] in
          guard let self, self.generation == gen else { return }
          self.isThinking = false
        }
      }
      do {
        let answer = try await Self.refine(
          refiner, lines: batch.lines, language: language, template: template, timeout: timeout)
        // Stops a cancelled batch (the recording stopped mid-tick) from
        // racing the final pass into the merge below — see the type doc.
        try Task.checkCancellation()

        let decided = CleanupBatch.apply(batch: batch, answer: answer)
        guard !decided.isEmpty else {
          // A wrong line count: the whole batch is discarded, same path as
          // a refusal (see `recordFailure`).
          await MainActor.run { [weak self] in
            guard let self, self.generation == gen else { return }
            self.recordFailure(for: batch)
            self.lastErrorMessage = "Could not read the last cleanup answer."
          }
          return
        }

        let mergedDecisions: [CleanupKey: CleanupDecision]? = await MainActor.run { [weak self] in
          guard let self, self.generation == gen else { return nil }
          for (key, decision) in decided {
            self.decisions[key] = decision
            // A key that reaches a decision this round earns a fresh
            // attempt budget for the next time its raw text changes.
            self.attempts[key] = 0
          }
          self.lastErrorMessage = nil
          return self.decisions
        }

        // The write itself stays off the main actor. `mergedDecisions` is
        // nil exactly when the generation guard above rejected the merge —
        // a stale batch must not write to a URL either, even its own old one.
        if let finalSegments, let mergedDecisions {
          let cleaned = CleanupOverlay.apply(
            mergedDecisions, to: LiveTranscript(segments: finalSegments))
          let text = cleaned.fileText()
          if !text.isEmpty {
            do {
              try text.write(to: destination.liveTranscriptURL, atomically: true, encoding: .utf8)
              Log.info(
                .transcription,
                "Live draft rewritten with cleanup: \(destination.liveTranscriptURL.lastPathComponent)")
            } catch {
              Log.error(
                .transcription, "Could not save the cleaned live draft: \(error.localizedDescription)")
            }
          }
        }
      } catch {
        // A refusal, a timeout, a decoding failure, a cancellation — all the
        // same to the retry policy: no decision this round, and the keys'
        // attempts rise so a deterministic refusal cannot be retried every
        // 4 s for the rest of the meeting. Guardrail refusals are ordinary,
        // about 1 batch in 12 on innocuous text — not worth more than a
        // notice.
        Log.notice(.transcription, "Live cleanup batch failed: \(error.localizedDescription)")
        await MainActor.run { [weak self] in
          guard let self, self.generation == gen else { return }
          self.recordFailure(for: batch)
          self.lastErrorMessage = error.localizedDescription
        }
      }
    }
    task = newTask
    return newTask
  }

  /// After `CleanupPlan.maxAttempts` failures with no decision, a key is
  /// recorded `.rejected` for the text it was last sent with. That, not a
  /// bare attempt count, is what lets a later rewrite of the same key be
  /// tried again: `CleanupPlan.next` only honours the attempt limit while
  /// the key has no decision, and a rewrite makes `decision.from` stop
  /// matching the segment's current text.
  private func recordFailure(for batch: CleanupPlan.Batch) {
    for (key, line) in zip(batch.keys, batch.lines) {
      let count = (attempts[key] ?? 0) + 1
      attempts[key] = count
      if count >= CleanupPlan.maxAttempts {
        decisions[key] = .rejected(from: line)
      }
    }
  }

  /// Runs one `refine` call under `timeout`, turning a timeout into a thrown
  /// error like any other so the catch-all in `runBatch` covers both.
  /// Reuses the lifted `withTimeout` (Timeout.swift) rather than a second,
  /// throwing copy of it.
  private static func refine(
    _ refiner: any TextRefiner, lines: [String], language: String?, template: String,
    timeout: TimeInterval
  ) async throws -> [String] {
    let outcome = await withTimeout(timeout) { () async -> Result<[String], Error> in
      do {
        return .success(
          try await refiner.refine(lines: lines, language: language, template: template))
      } catch {
        return .failure(error)
      }
    }
    guard let outcome else { throw CleanupTimeoutError() }
    return try outcome.get()
  }
}

/// Thrown by `LiveCleaner.refine` when the on-device model does not answer
/// within the tick or final-pass budget.
private struct CleanupTimeoutError: LocalizedError {
  var errorDescription: String? { "The on-device model did not answer in time." }
}
