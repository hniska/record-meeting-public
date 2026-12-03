import Foundation
import RecordMeetingCore

/// Keeps a deck of live cards (decisions, actions, risks, blockers,
/// questions) in the recording panel while the meeting happens.
///
/// Modelled on `LiveSummarizer`: same timer shape, same CLI, same guards.
/// The difference is what each tick does with the answer — structured JSON
/// merged into a running `CardDeck` in Core, instead of prose folded into a
/// running string. Merging (decode + evidence lookup + `CardMerge.apply`)
/// runs off the main actor, because it is real work and the timer tick must
/// stay cheap.
///
/// Like the live draft itself, nothing here may delay or fail a recording:
/// every failure is logged, the previous deck stays on screen, and the
/// recording carries on.
@MainActor
final class LiveCardExtractor: ObservableObject {
  /// What the feed shows: confirmed, not superseded, blockers first. Empty
  /// until the first item survives its confirmation rule.
  @Published private(set) var visible: [Card] = []
  /// True while a turn is in flight, so the panel can show it is working.
  @Published private(set) var isThinking = false
  /// Set after a failed or unreadable turn, cleared by the next good one.
  /// Shown quietly: it is not an error the user must act on.
  @Published private(set) var lastErrorMessage: String?

  /// The full deck, including provisional and superseded cards. Kept after
  /// `stop()` so the reader window can still show it once the recording ends.
  private(set) var deck = CardDeck()

  var isActive: Bool { timer != nil }
  var hasContent: Bool { !deck.cards.isEmpty }

  private var timer: Timer?
  private var task: Task<Void, Never>?
  /// Count of confirmed segments already sent to a turn, successful or not.
  private var marker = 0
  /// Bumped by every `start()`. A turn result carrying an older generation is
  /// discarded, so a late turn from recording A can never touch recording B.
  private var generation = 0
  private var source: (() -> [LiveSegment])?
  private var isPaused: (() -> Bool)?
  private var executable: URL?
  private var model = SummaryPreferences.defaultModel
  /// Fixed at `start()`, never re-read from the recorder later: a card write
  /// must always land beside the recording that produced it, even if a
  /// second recording starts before this one's final pass has run.
  private var destination: URL?

  /// Starts ticking. Does nothing when the CLI cannot be found: cards are
  /// off, and the recording proceeds either way.
  func start(source: @escaping () -> [LiveSegment], isPaused: @escaping () -> Bool, destination: URL) {
    stop()
    guard let executable = ClaudeCodeClient.locateExecutable(
      override: SummaryPreferences.cliPath())
    else {
      Log.notice(.summary, "Live cards are on but the claude CLI was not found")
      return
    }

    // Switched off and on again within one recording (same file): carry on
    // from the deck and marker we had, instead of re-deriving every card
    // from the start of the draft and overwriting the file with a fresh deck.
    let resuming = destination == self.destination && !deck.cards.isEmpty
    self.executable = executable
    self.model = SummaryPreferences.model()
    self.source = source
    self.isPaused = isPaused
    self.destination = destination
    if !resuming {
      self.deck = CardDeck()
      self.visible = []
      self.marker = 0
    }
    self.lastErrorMessage = nil
    generation += 1

    let interval = SummaryPreferences.rollingInterval()
    let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    Log.info(.summary, "Live cards every \(Int(interval))s with \(model)\(resuming ? ", resuming" : "")")
  }

  /// Stops ticking and kills any in-flight turn. Returns at once: the
  /// recording teardown must never wait for a model. `deck`/`visible`/
  /// `destination` are kept so the reader window can still show the cards
  /// after the recording stops, and so `finish(segments:)` can still write.
  func stop() {
    timer?.invalidate()
    timer = nil
    task?.cancel()
    task = nil
    isThinking = false
    source = nil
    isPaused = nil
  }

  /// One last turn over whatever confirmed segments were never sent, run
  /// after `stop()` and after the live draft has been finalised. Returns the
  /// task so the caller (`AppState.summarize`) can await it, or nil when
  /// there is nothing unsent, or no destination/executable was ever set.
  /// Does not depend on the timer or on `source`.
  func finish(segments: [LiveSegment]) -> Task<Void, Never>? {
    guard destination != nil, executable != nil else { return nil }
    guard let window = SegmentWindow.next(in: segments, sent: marker, minimumCharacters: 1)
    else { return nil }
    return runTurn(window)
  }

  private func tick() {
    // A turn still running means the model is slower than the interval.
    // Skip rather than stacking a second process on top.
    guard !isThinking else {
      Log.notice(.summary, "Live cards: previous turn still running, skipping this tick")
      return
    }
    guard isPaused?() != true else { return }
    guard let source, executable != nil, destination != nil else { return }

    guard let window = SegmentWindow.next(
      in: source(), sent: marker, minimumCharacters: LiveSummarizer.minimumNewCharacters)
    else { return }
    _ = runTurn(window)
  }

  /// Runs one extraction turn over `window` and merges the answer into the
  /// deck. Decoding and merging happen off the main actor: they are real
  /// work (evidence lookup over every token in the window), and the timer
  /// tick that calls this must stay cheap.
  private func runTurn(_ window: SegmentWindow.Window) -> Task<Void, Never> {
    // Read the template every turn, so an edit in Settings applies without
    // stopping the recording.
    let prompt = CardsPrompt.render(
      template: PromptPreferences.template(for: .liveCards),
      deck: deck,
      newText: SegmentWindow.text(of: window.segments))
    let deckSnapshot = deck
    let gen = generation
    guard let url = destination, let executable else {
      // Guarded by callers already, but keeps this function safe on its own.
      return Task {}
    }
    let currentModel = model

    isThinking = true
    let newTask = Task.detached(priority: .utility) { [weak self] in
      defer {
        // A stale turn (an older generation, e.g. from a recording that has
        // since stopped and restarted) must not clear the current turn's
        // in-flight flag — that would let two turns run at once.
        Task { @MainActor [weak self] in
          guard let self, self.generation == gen else { return }
          self.isThinking = false
        }
      }
      do {
        let client = ClaudeCodeClient(executable: executable, model: currentModel)
        let text = try await client.completeStructured(
          systemPrompt: PromptTemplate.cardsSystemPrompt, prompt: prompt,
          schema: CardExtraction.jsonSchema, timeout: 90)
        try Task.checkCancellation()

        guard let extraction = CardExtraction.decode(text) else {
          // A turn whose output cannot be parsed does not count: the marker
          // does not advance and the deck is untouched, so the same range is
          // retried next tick.
          await MainActor.run { [weak self] in
            guard let self else { return }
            Log.notice(.summary, "Live cards: unreadable turn, pass not counted")
            self.lastErrorMessage = "Could not read the last answer."
          }
          return
        }

        let result = CardMerge.apply(
          extraction: extraction, window: EvidenceIndex(segments: window.segments),
          deck: deckSnapshot, now: Date())

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try? encoder.encode(result.deck)

        await MainActor.run { [weak self] in
          guard let self, self.generation == gen else { return }
          self.deck = result.deck
          self.visible = result.deck.visible
          self.marker = window.nextMarker
          self.lastErrorMessage = nil
          Log.notice(
            .summary,
            "Live cards: +\(result.added) added ~\(result.updated) updated, "
              + "\(result.droppedForEvidence) dropped for evidence")

          // Gated on the same generation check above: a stale turn (from a
          // recording that has since stopped and restarted) must not write
          // to a URL, even its own old one. The write itself still happens
          // off the main actor.
          if let data {
            Task.detached {
              do {
                try data.write(to: url, options: .atomic)
              } catch {
                Log.error(.summary, "Could not save the live cards: \(error.localizedDescription)")
              }
            }
          }
        }
      } catch is CancellationError {
        // The recording stopped, or the user cancelled. Not worth a word.
      } catch {
        // Keep the previous deck on screen; a failed tick is not a reason to
        // lose what the meeting already produced.
        Log.error(.summary, "Live cards tick failed: \(error.localizedDescription)")
        await MainActor.run { [weak self] in self?.lastErrorMessage = error.localizedDescription }
      }
    }
    task = newTask
    return newTask
  }
}
