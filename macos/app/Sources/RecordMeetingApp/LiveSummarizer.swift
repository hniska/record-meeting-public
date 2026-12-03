import Foundation
import RecordMeetingCore

/// Keeps a running summary in the recording panel while the meeting happens.
///
/// It reads the on-device live draft that is already being produced and asks
/// Claude Code, every couple of minutes, to fold the newest part into the
/// notes so far. Each tick is a fresh stateless call: previous summary in,
/// updated summary out. No resumed session, so nothing accumulates and a
/// long meeting does not grow an ever larger context.
///
/// It obeys the same rule as the live draft itself: nothing here may delay or
/// fail a recording. Every failure is logged, the previous summary stays on
/// screen, and the recording carries on.
@MainActor
final class LiveSummarizer: ObservableObject {
  /// The running notes, parsed for the panel. Empty until the first answer.
  @Published private(set) var blocks: [NotesBlock] = []
  /// True while a turn is in flight, so the panel can show it is working.
  @Published private(set) var isThinking = false
  /// Set after a failed turn, cleared by the next good one. The panel shows
  /// this quietly: it is not an error the user must act on.
  @Published private(set) var lastErrorMessage: String?

  /// Below this, a tick is not worth a turn. Roughly a sentence or two.
  static let minimumNewCharacters = 200

  private(set) var summary = ""

  private var timer: Timer?
  private var task: Task<Void, Never>?
  /// How far into the draft the last tick had already seen.
  private var marker = 0
  private var source: (() -> String)?
  private var isPaused: (() -> Bool)?
  private var executable: URL?
  private var model = SummaryPreferences.defaultModel

  var isActive: Bool { timer != nil }

  /// Starts ticking. Does nothing when the user has not switched rolling
  /// notes on, or when the CLI cannot be found: both are normal, and the
  /// recording proceeds either way.
  func start(source: @escaping () -> String, isPaused: @escaping () -> Bool) {
    stop()
    guard SummaryPreferences.rollingNotes() else { return }
    guard let executable = ClaudeCodeClient.locateExecutable(
      override: SummaryPreferences.cliPath())
    else {
      Log.notice(.summary, "Rolling notes are on but the claude CLI was not found")
      return
    }

    self.executable = executable
    self.model = SummaryPreferences.model()
    self.source = source
    self.isPaused = isPaused
    self.summary = ""
    self.blocks = []
    self.marker = 0
    self.lastErrorMessage = nil

    let interval = SummaryPreferences.rollingInterval()
    let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    Log.info(.summary, "Rolling notes every \(Int(interval))s with \(model)")
  }

  /// Stops ticking and kills any in-flight turn. Returns at once: the
  /// recording teardown must never wait for a model.
  func stop() {
    timer?.invalidate()
    timer = nil
    task?.cancel()
    task = nil
    isThinking = false
    source = nil
    isPaused = nil
  }

  private func tick() {
    // A turn that is still running means the model is slower than the
    // interval. Skip rather than stacking a second process on top.
    guard !isThinking else {
      Log.notice(.summary, "Rolling notes: previous turn still running, skipping this tick")
      return
    }
    guard isPaused?() != true else { return }
    guard let executable, let source else { return }

    let transcript = source()
    guard let newText = RollingDelta.newText(
      in: transcript, since: marker, minimumCharacters: Self.minimumNewCharacters)
    else { return }
    marker = transcript.count

    // Read the template every tick, so an edit in Settings applies without
    // stopping the recording.
    let prompt = PromptTemplate.render(
      template: PromptPreferences.template(for: .rollingNotes),
      values: [
        PromptTemplate.summaryPlaceholder: summary,
        PromptTemplate.newTextPlaceholder: newText,
      ])
    let currentModel = model

    isThinking = true
    task = Task { [weak self] in
      defer { Task { @MainActor in self?.isThinking = false } }
      do {
        let client = ClaudeCodeClient(executable: executable, model: currentModel)
        // Shorter than the batch summary: a running note that takes minutes
        // is no longer live, and the next tick is close behind.
        let updated = try await client.complete(
          systemPrompt: PromptTemplate.systemPrompt, prompt: prompt, timeout: 90)
        try Task.checkCancellation()
        await MainActor.run {
          guard let self else { return }
          self.summary = updated
          self.blocks = NotesMarkdown.blocks(from: updated)
          self.lastErrorMessage = nil
        }
      } catch is CancellationError {
        // The recording stopped, or the user cancelled. Not worth a word.
      } catch {
        // Keep the previous summary on screen; a failed tick is not a reason
        // to lose what the meeting already produced.
        Log.error(.summary, "Rolling notes tick failed: \(error.localizedDescription)")
        await MainActor.run { self?.lastErrorMessage = error.localizedDescription }
      }
    }
  }
}
