import Foundation
import RecordMeetingCore
import SwiftUI

@MainActor
final class AppState: ObservableObject {
  /// The single instance. Transcript windows are opened from places with no
  /// SwiftUI environment (a notification action, the menu), so they resolve
  /// the state through here rather than having it threaded down.
  private(set) static weak var shared: AppState?

  let recorder: Recorder
  let keychain: Keychain
  let hotkey: HotkeyManager
  /// Running notes shown in the panel while recording. Off unless the user
  /// switched rolling notes on in Settings.
  let liveNotes = LiveSummarizer()
  /// Live decision/action/risk/blocker cards shown in the panel while
  /// recording. Off unless the user switched cards on in Settings. Only one
  /// of `liveNotes`/`liveCards` runs per recording — see `LiveNoteMode`.
  let liveCards = LiveCardExtractor()
  /// The optional on-device draft transcript. Separate from `recorder` on
  /// purpose: it must never be able to stop or delay a recording.
  let live = LiveTranscriptStore()
  /// Cleans the live draft with the on-device model (fillers, false starts,
  /// punctuation). Off unless the user switched it on in Settings. A plain
  /// `let`, not `@Published`: the menu observes `AppState`, and this can
  /// publish several times a second while a batch is decided.
  let liveCleaner = LiveCleaner()
  /// What the floating panel says after Stop. A plain `let`, not `@Published`:
  /// the menu observes `AppState`, and only the panel observes this.
  let savedMeeting = SavedMeetingTracker()

  @Published var lastError: String?
  /// The meeting `lastError` is about, when it is about one, so the menu can
  /// offer to open it.
  @Published var lastErrorMeeting: URL?
  /// True while a transcription is uploading/polling. Guards against starting a
  /// second transcription (or transcribing while recording) — both would clobber
  /// the single shared `recorder.transcriptionStatus`.
  @Published private(set) var isTranscribing = false
  /// True while Claude Code is writing the meeting notes. Separate from
  /// `isTranscribing` because a summary can also be started on its own, long
  /// after the recording that produced the transcript.
  @Published private(set) var isSummarizing = false
  /// The audio file of the meeting being transcribed, if any. Per meeting,
  /// not a global "last result": a completion is tied to the recording it was
  /// started for, even when another recording has started since. Changes
  /// only when a transcription starts or ends, like `isTranscribing`.
  @Published private(set) var transcribingURL: URL?
  /// The audio file of the meeting whose notes are being written, if any.
  @Published private(set) var summarizingURL: URL?
  /// The meeting whose notes are the automatic step after its transcription.
  /// Nil for notes the user asked for. Not `@Published`: `summarizingURL`
  /// publishes when these notes start and end, and the menu must stay quiet.
  private(set) var followOnNotesURL: URL?
  /// Something the user must act on, per meeting: a transcription that failed
  /// or never started. Cleared when that meeting's transcription starts again.
  @Published private(set) var problems: [URL: String] = [:]
  /// The meeting whose transcript just became ready, so the menu can offer
  /// Continue in… without a notification. Set in the same main-actor turn as
  /// the other end-of-transcription publishes (one menu rebuild); cleared
  /// when the user opens that meeting or dismisses the item.
  @Published private(set) var readyMeeting: URL?
  /// Bumped whenever the set of recordings on disk changes.
  ///
  /// `RecentRecordingsMenu` reads the folder in its body, but `MenuBarExtra`
  /// only rebuilds that body when something it observes publishes. Deleting a
  /// recording touches the disk and nothing else, so without this the deleted
  /// entry stayed in the menu until the next recording — and clicking it again
  /// found nothing. Publishing here is safe under the menu-rebuild rule: it
  /// only ever happens on a menu click, which closes the menu anyway.
  @Published private(set) var recordingsRevision = 0

  /// When true, the floating RecordingPanel is hidden and the menu bar
  /// shows a live recording label instead. Resets to false on stopRecording().
  @Published var panelCollapsed = false

  /// The preferences this recording started with, carried to the
  /// transcription that follows. A change in the menu or in Settings during
  /// the recording applies to the next one. Not `@Published`: the menu
  /// observes `AppState`, and a rebuild closes the menu under the pointer.
  private var session = SessionPreferences.snapshot()
  private var sessionLanguage: String? { session.language }
  /// Whether the rolling notes ran in this recording, so `stopRecording()`
  /// saves them. `liveNotes.summary` alone cannot say: it keeps the previous
  /// meeting's notes until the next `start()`.
  private var sessionUsesNotes = false

  /// The in-flight transcription work, if any. Cancelling it lets the user
  /// abort an upload/poll in progress.
  private var transcriptionTask: Task<Void, Never>?
  /// The in-flight summary, if any. Cancelling it kills the `claude` process.
  private var summaryTask: Task<Void, Never>?
  /// The live-cards final pass started by `stopRecording()`, if any.
  /// `summarize(transcriptURL:)` awaits it so a reader opened right after
  /// stop sees a complete `.cards.json`.
  private var cardsFinishTask: Task<Void, Never>?
  /// Whether the recording that just started (or is running) uses the cards
  /// tier, so `stopRecording()` knows whether to run a final pass. Set once
  /// per recording in `startRecording()`, consumed once in `stopRecording()`.
  private var sessionUsesCards = false
  /// Whether this recording ever ran live cleanup, so `writeLiveDraft(for:)`
  /// knows whether to write the raw sidecar and run a final cleanup pass.
  /// Set whenever `liveCleaner.start()` is called — in `startRecording()` or
  /// mid-recording via `liveCleanupChanged()` — consumed once in
  /// `writeLiveDraft(for:)`. `liveCleaner.isActive` cannot answer this by
  /// itself: by the time `writeLiveDraft` runs, `stopRecording()` has already
  /// stopped the timer.
  private var sessionUsesCleanup = false
  /// Which live tier runs right now, so a mode change in Settings knows what
  /// to stop. Not `@Published`: the menu observes `AppState`.
  private var runningLiveMode: LiveNoteMode = .off

  /// Can a "transcribe an existing file" action start right now? One
  /// transcription at a time; a recording in progress does not block it.
  var canTranscribeFile: Bool { !isTranscribing }

  /// What the app is doing, per meeting, for the rows and the detail view.
  var activity: MeetingActivity {
    var activity = MeetingActivity()
    activity.recordingURL = recorder.isRecording ? recorder.outputURL : nil
    activity.isPaused = recorder.isPaused
    activity.transcribingURL = transcribingURL
    activity.summarizingURL = summarizingURL
    activity.problems = problems
    return activity
  }

  /// Can a summary start right now? Unlike transcription this does not care
  /// about recording: the notes come from a file, not from the microphone.
  var canSummarize: Bool { !isSummarizing }

  init() {
    let kc = Keychain(service: Constants.keychainService)
    self.keychain = kc
    self.recorder = Recorder()
    self.hotkey = HotkeyManager()

    hotkey.onFire = { [weak self] in
      guard let self else { return }
      Task { @MainActor in
        await self.toggleRecording()
      }
    }
    hotkey.register(keyCode: Constants.defaultHotkeyCode, modifiers: Constants.defaultHotkeyMods)
    Self.shared = self

    Notifier.shared.requestAuthorization()
  }

  func toggleRecording() async {
    if recorder.isRecording {
      await stopRecording()
    } else {
      await startRecording()
    }
  }

  func startRecording() async {
    guard !recorder.isRecording else { return }
    // No dialog: the language is the remembered choice (Recording Options in
    // the menu, or Settings), so the global shortcut starts at once. Read
    // once here, so the live draft and the transcription after Stop agree.
    session = SessionPreferences.snapshot()
    sessionUsesNotes = false
    // A new recording replaces the panel of the previous meeting. Its work
    // continues, and the result goes to the menu and the notification.
    savedMeeting.clear()
    let language = session.language
    // Built here so the catch block below can still see whether a tap was
    // ever created, to know whether to tear down the live tier on failure.
    var tap: AudioMixer.LiveTap?
    do {
      // Built first, but in its own do/catch inside the store: a live tier
      // that cannot start returns nil and the recording proceeds without it.
      tap = await makeLiveTapIfEnabled(language: language)
      recorder.onMicrophoneLost = { message in
        Notifier.shared.microphoneLost(message: message)
      }
      try await recorder.start(liveTap: tap)
      Log.info(.recording, "Recording started")
      // Only useful when there is a draft to summarize/extract from; the tap
      // being nil means the live tier is off or could not start. A change in
      // Settings later in the recording goes through `liveNoteModeChanged()`.
      if tap != nil {
        startLiveTier(SummaryPreferences.liveNoteMode())
        startCleanupTierIfReady(language: language)
      }
      showRecordingPanel()
      // The new meeting shows up in the recordings window at once.
      recordingsRevision += 1
    } catch {
      // A failed start must not leave the on-device transcriber running: it
      // was already started above, independently of `recorder.start`.
      if tap != nil {
        _ = await live.finish()
      }
      fail(.recording, log: "Could not start recording: \(error.localizedDescription)")
      showStartFailure(RecordingStartFailure(error: error))
    }
  }

  /// The menu alone is not enough: a start often comes from the global
  /// shortcut, and nobody opens the menu to check. macOS can hide a
  /// notification during Focus and screen sharing, so the panel comes first.
  private func showStartFailure(_ failure: RecordingStartFailure) {
    RecordingPanel.showStartFailure(
      failure,
      onTryAgain: { [weak self] in
        // Closed first, so a second click cannot start a second attempt.
        RecordingPanel.hide()
        Task { @MainActor in await self?.startRecording() }
      },
      onClose: { RecordingPanel.hide() })
    Notifier.shared.recordingDidNotStart(message: failure.reason)
  }

  /// Applies a change of the "While recording" mode to the recording in
  /// progress. Called by Settings after it has written the new mode. Without
  /// a recording, or without a live draft, there is nothing to change: the
  /// next recording reads the mode when it starts.
  func liveNoteModeChanged() {
    guard let plan = LiveTierSwitch.plan(
      running: runningLiveMode, requested: SummaryPreferences.liveNoteMode(),
      isRecording: recorder.isRecording, hasLiveDraft: live.isActive)
    else { return }
    if let stop = plan.stop { stopLiveTier(stop) }
    if let start = plan.start { startLiveTier(start) }
    Log.info(.summary, "Live tier switched to \(SummaryPreferences.liveNoteMode().title) mid-recording")
  }

  /// Starts one live tier over the running draft. `sessionUsesCards` is
  /// sticky for the recording: once cards ran, the final pass in
  /// `stopRecording()` has a deck to complete, even if cards were switched
  /// off again later.
  private func startLiveTier(_ mode: LiveNoteMode) {
    switch mode {
    case .off:
      break
    case .notes:
      liveNotes.start(
        source: { [weak self] in self?.live.transcript.fileText() ?? "" },
        isPaused: { [weak self] in self?.recorder.isPaused ?? true })
      sessionUsesNotes = true
    case .cards:
      guard let url = recorder.outputURL else { return }
      liveCards.start(
        source: { [weak self] in self?.live.transcript.segments ?? [] },
        isPaused: { [weak self] in self?.recorder.isPaused ?? true },
        destination: url.cardsURL)
      sessionUsesCards = true
    }
    runningLiveMode = mode
  }

  private func stopLiveTier(_ mode: LiveNoteMode) {
    switch mode {
    case .off: break
    case .notes: liveNotes.stop()
    case .cards: liveCards.stop()
    }
    runningLiveMode = .off
  }

  /// Applies a change of the live-cleanup toggle to the recording in
  /// progress, mirroring `liveNoteModeChanged()`. Without a recording, or
  /// without a live draft, there is nothing to change: the next recording
  /// reads the preference when it starts.
  func liveCleanupChanged() {
    guard recorder.isRecording, live.isActive else { return }
    let wants = LiveCleanupPreferences.isEnabled()
    guard wants != liveCleaner.isActive else { return }
    if wants {
      startCleanupTierIfReady(language: sessionLanguage)
    } else {
      liveCleaner.stop()
    }
    // Only log what actually happened: `startCleanupTierIfReady` is a no-op
    // when the model is not `.ready`, and a silent no-op should not claim to
    // have switched anything on.
    if liveCleaner.isActive == wants {
      Log.info(.transcription, "Live cleanup switched \(wants ? "on" : "off") mid-recording")
    }
  }

  /// Starts the cleanup tier over the running draft when the preference is
  /// on and the on-device model reports `.ready`. Called from
  /// `startRecording()` (only once a live-draft tap exists) and from
  /// `liveCleanupChanged()`. `sessionUsesCleanup` is sticky for the
  /// recording, like `sessionUsesCards`: once cleanup ran, `writeLiveDraft`
  /// still writes the raw sidecar and runs the final pass, even if the
  /// toggle is switched off again before the recording stops.
  private func startCleanupTierIfReady(language: String?) {
    guard LiveCleanupPreferences.isEnabled(),
      CleanupRefinerFactory.availability(language: language) == .ready,
      let url = recorder.outputURL
    else { return }
    liveCleaner.start(
      source: { [weak self] in self?.live.transcript.segments ?? [] },
      isPaused: { [weak self] in self?.recorder.isPaused ?? true },
      language: language, destination: url)
    sessionUsesCleanup = true
  }

  /// Returns nil when the live draft is switched off, has no model, or failed
  /// to start. Never throws: recording does not depend on it.
  private func makeLiveTapIfEnabled(language: String?) async -> AudioMixer.LiveTap? {
    guard LivePreferences.isEnabled() else { return nil }
    guard LiveTranscriptStore.isModelDownloaded else {
      Log.info(.transcription, "Live draft is on but the speech model is not downloaded")
      return nil
    }
    return await live.start(languageCode: language, sourceSampleRate: 48000)
  }

  func stopRecording() async {
    // First, so no new turn starts and any in-flight one is killed. This
    // returns at once: teardown never waits for a model.
    liveNotes.stop()
    liveCards.stop()
    liveCleaner.stop()
    runningLiveMode = .off
    // Controls the user hid stay hidden: the menu bar reports the result.
    // With no recording there is nothing to change: a panel that shows now
    // belongs to the meeting that stopped before.
    let stoppingURL = recorder.outputURL
    if let stoppingURL, !panelCollapsed {
      showSavedMeetingPanel(for: stoppingURL)
    } else if stoppingURL != nil {
      RecordingPanel.hide()
    }
    panelCollapsed = false
    // `recorder.stop()` releases the audio file writer, so the .m4a is
    // already complete when this returns. Only then wait for the draft.
    guard let outputURL = await recorder.stop() else {
      if stoppingURL != nil { closeSavedMeetingPanel() }
      return
    }
    Log.info(.recording, "Recording stopped: \(outputURL.lastPathComponent)")
    // The audio is safe now; say so before any processing starts.
    savedMeeting.apply(.audioSaved(expectsTranscript: session.transcribeAfterRecording), for: outputURL)
    recordingsRevision += 1
    saveRollingNotes(for: outputURL)
    let draft = await writeLiveDraft(for: outputURL)
    if sessionUsesCards {
      sessionUsesCards = false
      // The FINAL segments — the ones `live.finish()` (inside
      // `writeLiveDraft`) returned, not a fresh read of the store — so the
      // last pass sees exactly what was written to `.live.txt`. Not awaited
      // here: teardown must not wait for a model, `summarize` awaits it.
      cardsFinishTask = liveCards.finish(segments: draft.segments)
    }
    await transcribeAfterRecording(outputURL: outputURL)
  }

  /// Transcribes what was just recorded, without asking anything. The language
  /// was settled before the recording began, and whether to transcribe at all
  /// is a standing choice in the menu — so there is nothing left to ask.
  private func transcribeAfterRecording(outputURL: URL) async {
    guard session.transcribeAfterRecording else {
      Log.info(.transcription, "Transcription after a recording is switched off")
      return
    }
    guard !isTranscribing else {
      Log.notice(.transcription,
                 "Skipped transcription of \(outputURL.lastPathComponent): another transcription is in progress")
      markProblem("Transcription not started: another transcription was running.", for: outputURL)
      return
    }
    await runTranscription(outputURL: outputURL, language: sessionLanguage)
  }

  /// "Create Transcript" / "Retry" in the meeting window. Uses the language
  /// the user picked there, and asks nothing else.
  func createTranscript(for audioURL: URL, language: String?) async {
    guard canTranscribeFile, activity.recordingURL != audioURL else {
      Log.notice(.transcription, "Ignored transcribe request for \(audioURL.lastPathComponent): busy")
      return
    }
    await runTranscription(outputURL: audioURL, language: language)
  }

  /// Saves the rolling notes beside the audio. They used to live only in the
  /// reader window's memory, until the next recording cleared them.
  private func saveRollingNotes(for outputURL: URL) {
    guard sessionUsesNotes else { return }
    sessionUsesNotes = false
    let text = liveNotes.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    do {
      try text.write(to: outputURL.rollingNotesURL, atomically: true, encoding: .utf8)
      Log.info(.summary, "Rolling notes saved: \(outputURL.rollingNotesURL.lastPathComponent)")
    } catch {
      Log.error(.summary, "Could not save the rolling notes: \(error.localizedDescription)")
    }
  }

  /// Opens the recordings window on one meeting, or on the list.
  func openMeeting(_ url: URL? = nil) {
    if let url, url == readyMeeting { readyMeeting = nil }
    RecordingsWindow.open(state: self, select: url)
  }

  func dismissReadyMeeting() {
    readyMeeting = nil
  }

  /// Opens a transcript or notes file where it lives: its meeting in the
  /// recordings window, or its own window for a file outside the library.
  func openFile(_ url: URL) {
    if let meeting = MeetingLibrary.meeting(containing: url, in: Constants.recordingsDirectory) {
      openMeeting(meeting.audioURL)
    } else {
      TranscriptWindow.open(fileURL: url)
    }
  }

  /// The meeting being recorded, if any.
  func openCurrentMeeting() {
    openMeeting(recorder.outputURL)
  }

  func dismissProblem(for url: URL) {
    problems[url] = nil
  }

  /// Moves every file of one recording to the Trash, after asking.
  ///
  /// The Trash, not `removeItem`: a meeting cannot be recorded again, and the
  /// user is one wrong menu item away from losing it. Recovery has to stay
  /// possible.
  func renameMeeting(_ url: URL) {
    let meeting = Meeting.discover(url)
    guard let text = RenameMeetingPrompt.ask(
      current: meeting.customTitle, dateTitle: meeting.dateTitle())
    else { return }
    do {
      try MeetingTitle.save(text, for: url)
      // After a click in a window, so no menu is open that a publish can close.
      recordingsRevision += 1
    } catch {
      Log.error(.app, "Could not save the title of \(url.lastPathComponent): \(error)")
      lastError = "Could not save the title: \(error.localizedDescription)"
      lastErrorMeeting = url
    }
  }

  func deleteRecording(_ url: URL) {
    let files = RecordingFiles.all(for: url)
    guard !files.isEmpty else {
      // The menu was showing something that is already gone. Say nothing and
      // refresh, rather than reporting an error the user cannot act on.
      Log.notice(.app, "\(url.lastPathComponent) is no longer on disk; refreshing the list")
      recordingsRevision += 1
      return
    }
    guard DeleteRecordingPrompt.confirm(files: files) else { return }

    var trashed: [URL] = []
    var failures: [String] = []
    for file in files {
      do {
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        trashed.append(file)
      } catch {
        failures.append("\(file.lastPathComponent): \(error.localizedDescription)")
      }
    }

    problems[url] = nil
    if lastErrorMeeting == url { lastErrorMeeting = nil }
    if readyMeeting == url { readyMeeting = nil }
    if savedMeeting.progress?.meeting == url { closeSavedMeetingPanel() }

    // The folder changed, so the menu has to read it again.
    recordingsRevision += 1

    if failures.isEmpty {
      Log.info(.app, "Moved \(trashed.count) file(s) of \(url.lastPathComponent) to the Trash")
    } else {
      fail(
        .app,
        log: "Could not move every file of \(url.lastPathComponent) to the Trash: "
          + failures.joined(separator: "; "),
        user: "Some files of that recording could not be moved to the Trash.")
    }
  }

  /// Saves `meeting_x.live.txt` beside the audio — cleaned wherever the
  /// on-device model produced a decision, raw everywhere else — and, when
  /// cleanup ran this recording, also `meeting_x.live.raw.txt` with the
  /// untouched draft. Any failure is logged and dropped: the accurate
  /// transcription must still run. Returns the final `LiveTranscript` (empty
  /// when the live tier was never started), so a caller that needs the very
  /// last segments — `liveCards.finish(segments:)` — reads the same ones this
  /// method just finished with, not a fresh, possibly-different read of the
  /// store.
  ///
  /// `liveCleaner.finish(segments:destination:)` is started right after the
  /// file writes below, and deliberately not awaited — teardown must never
  /// wait for a model. Nothing reads `.live.txt` in between, so there is
  /// nothing to synchronise with; the pass cleans the held-back tail under
  /// its own budget and, if it produces anything, rewrites the file a few
  /// seconds later.
  @discardableResult
  private func writeLiveDraft(for outputURL: URL) async -> LiveTranscript {
    guard live.needsFinishing else { return live.transcript }
    let draft = await live.finish()
    let usedCleanup = sessionUsesCleanup
    sessionUsesCleanup = false

    let text = liveCleaner.apply(to: draft).fileText()
    if !text.isEmpty {
      do {
        try text.write(to: outputURL.liveTranscriptURL, atomically: true, encoding: .utf8)
        Log.info(.transcription, "Live draft saved: \(outputURL.liveTranscriptURL.lastPathComponent)")
      } catch {
        Log.error(.transcription, "Could not save the live draft: \(error.localizedDescription)")
      }
    }

    if usedCleanup {
      let rawText = draft.fileText()
      if !rawText.isEmpty {
        do {
          try rawText.write(to: outputURL.liveRawTranscriptURL, atomically: true, encoding: .utf8)
        } catch {
          Log.error(.transcription, "Could not save the raw live draft: \(error.localizedDescription)")
        }
      }
      // Not awaited, on purpose — see the doc comment above.
      _ = liveCleaner.finish(segments: draft.segments, destination: outputURL)
    }
    return draft
  }

  /// Transcribe an older/existing audio file the user picked. A file outside
  /// the recordings folder is copied there first, so it is a meeting like any
  /// other. Reuses the live recording pipeline (language prompt → copy → key
  /// check → upload/poll → write the `.diarized.txt` beside the meeting).
  func transcribeFile(_ url: URL) async {
    guard canTranscribeFile, !isImporting else {
      Log.notice(.transcription, "Ignored transcribe request for \(url.lastPathComponent): busy")
      return
    }
    Log.info(.transcription, "Transcribing existing file: \(url.path)")
    await promptAndTranscribe(outputURL: url)
  }

  func collapsePanel() {
    panelCollapsed = true
    RecordingPanel.hide()
  }

  func expandPanel() {
    panelCollapsed = false
    showRecordingPanel()
  }

  func cancelTranscription() {
    transcriptionTask?.cancel()
  }

  func cancelSummary() {
    summaryTask?.cancel()
  }

  /// Turn a transcript into `meeting_x.notes.md` with the locally installed
  /// Claude Code CLI, using whatever account it is already logged in with.
  ///
  /// Never called automatically unless the user switched that on in Settings:
  /// it spends their Claude subscription usage.
  func summarize(transcriptURL: URL) async {
    guard canSummarize else {
      Log.notice(.summary, "Ignored summarize request for \(transcriptURL.lastPathComponent): busy")
      return
    }
    // The cards final pass may still be writing `.cards.json`; wait for it so
    // anything that reads the file after this point sees it complete.
    if let pending = cardsFinishTask {
      await pending.value
      cardsFinishTask = nil
    }
    guard let executable = ClaudeCodeClient.locateExecutable(
      override: SummaryPreferences.cliPath())
    else {
      fail(.summary,
           log: "Could not find the claude CLI",
           user: "Could not find the Claude Code CLI. Set its path in Settings.")
      return
    }
    let transcript = (try? String(contentsOf: transcriptURL, encoding: .utf8)) ?? ""
    guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      fail(.summary,
           log: "Refusing to summarize an empty transcript: \(transcriptURL.lastPathComponent)",
           user: "That transcript is empty, so there is nothing to summarize.")
      return
    }

    // Read the template on every call, so an edit in Settings takes effect
    // straight away with no restart.
    let prompt = PromptTemplate.render(
      template: PromptPreferences.template(for: .meetingNotes), transcript: transcript)
    let notesURL = transcriptURL.notesURL
    let model = SummaryPreferences.model()
    let meetingURL = transcriptURL.candidateAudioURLs
      .first { FileManager.default.fileExists(atPath: $0.path) } ?? transcriptURL

    let task = Task { [weak self] in
      guard let self else { return }
      self.isSummarizing = true
      self.summarizingURL = meetingURL
      defer {
        self.isSummarizing = false
        self.summarizingURL = nil
        self.summaryTask = nil
        if self.recorder.transcriptionStatus == Self.summarizingStatus {
          self.recorder.setTranscriptionStatus(nil)
        }
      }
      self.recorder.setTranscriptionStatus(Self.summarizingStatus)
      Log.info(.summary, "Summarizing \(transcriptURL.lastPathComponent) with \(model)")
      do {
        let client = ClaudeCodeClient(executable: executable, model: model)
        let notes = try await client.complete(
          systemPrompt: PromptTemplate.systemPrompt, prompt: prompt, timeout: 600)
        try Task.checkCancellation()
        try notes.write(to: notesURL, atomically: true, encoding: .utf8)
        self.recordingsRevision += 1
        Log.info(.summary, "Notes written: \(notesURL.lastPathComponent)")
        Notifier.shared.notesReady(notesURL: notesURL, transcriptURL: transcriptURL)
      } catch is CancellationError {
        Log.notice(.summary, "Summary cancelled by user")
      } catch {
        self.fail(.summary, log: "Summary failed: \(error.localizedDescription)",
                  meeting: meetingURL)
        Notifier.shared.summaryFailed(message: error.localizedDescription)
      }
    }
    summaryTask = task
    await task.value
  }

  func togglePause() {
    if recorder.isPaused {
      do {
        try recorder.resume()
      } catch {
        fail(.recording, log: "Could not resume recording: \(error.localizedDescription)")
      }
    } else {
      recorder.pause()
    }
  }

  /// Surface a user-facing error and log it in one place. `user` defaults to
  /// the log message when the two should be identical.
  private func fail(_ category: LogCategory, log: String, user: String? = nil, meeting: URL? = nil) {
    Log.error(category, log)
    lastError = user ?? log
    lastErrorMeeting = meeting
  }

  /// Records a problem for one meeting and tells the panel about it.
  private func markProblem(_ problem: String, for url: URL) {
    problems[url] = problem
    savedMeeting.apply(.problem, for: url)
  }

  /// Changes the floating controller into the status of the meeting that is
  /// stopping. Tied to that meeting's URL.
  private func showSavedMeetingPanel(for url: URL) {
    savedMeeting.begin(meeting: url)
    RecordingPanel.showSaved(
      tracker: savedMeeting,
      onOpenMeeting: { [weak self] in
        self?.openMeeting(url)
        self?.closeSavedMeetingPanel()
      },
      onClose: { [weak self] in
        self?.closeSavedMeetingPanel()
      }
    )
  }

  /// Also for an explicit close. With no progress, later events do nothing, so
  /// the panel stays closed.
  private func closeSavedMeetingPanel() {
    guard savedMeeting.progress != nil else { return }
    savedMeeting.clear()
    RecordingPanel.hide()
  }

  private func showRecordingPanel() {
    RecordingPanel.show(
      recorder: recorder,
      live: live,
      language: session.languageTitle,
      onStop: { [weak self] in
        Task { @MainActor in await self?.stopRecording() }
      },
      onCollapse: { [weak self] in
        self?.collapsePanel()
      },
      onOpenMeeting: { [weak self] in
        self?.openCurrentMeeting()
      },
      onTogglePause: { [weak self] in
        self?.togglePause()
      }
    )
  }

  private func promptAndTranscribe(outputURL: URL) async {
    guard !isTranscribing else {
      fail(.transcription,
           log: "Skipped transcription of \(outputURL.lastPathComponent): another transcription is in progress",
           user: "Another transcription is running. Try again when it is done.")
      return
    }
    let library = Constants.recordingsDirectory
    let copies = !AudioImport.isInLibrary(outputURL, library: library)
    // First, so Skip leaves nothing behind.
    let choice = await TranscriptionPrompt.show(copiesIntoLibrary: copies)
    switch choice {
    case .skip, .cancel:
      return
    case .language(let lang):
      guard let meeting = await importIntoLibrary(outputURL, library: library) else { return }
      // The prompt and the copy both give other work time to start, such as
      // the transcription of a recording that was stopped. The file is a
      // meeting now, so its row can say so and offer Retry.
      guard !isTranscribing else {
        Log.notice(.transcription, "Skipped transcription of \(meeting.lastPathComponent): another transcription is in progress")
        markProblem("Transcription not started: another transcription was running.", for: meeting)
        return
      }
      await runTranscription(outputURL: meeting, language: lang)
    }
  }

  /// Returns the audio URL of the meeting, or nil when the copy failed. The
  /// recordings window opens on the meeting at once, so the user sees where
  /// the file went and the progress of the transcription.
  private func importIntoLibrary(_ source: URL, library: URL) async -> URL? {
    isImporting = true
    defer { isImporting = false }
    let now = Date()
    let plan = AudioImport.plan(source: source, library: library, now: now)
    do {
      try await Task.detached { try AudioImport.perform(plan, from: source, now: now) }.value
    } catch {
      fail(.transcription,
           log: "Could not copy \(source.lastPathComponent) into the recordings folder: \(error.localizedDescription)",
           user: "Could not copy the audio file into Recordings. It was not imported.")
      Notifier.shared.importFailed(message: error.localizedDescription)
      return nil
    }
    if plan.needsCopy {
      Log.info(.transcription, "Imported \(source.lastPathComponent) as \(plan.destination.lastPathComponent)")
    }
    // After a click, at the moment `isTranscribing` is about to publish too.
    recordingsRevision += 1
    openMeeting(plan.destination)
    return plan.destination
  }

  private func runTranscription(outputURL: URL, language: String?) async {
    var apiKey = keychain.get(account: Constants.keychainAccountAssemblyAI) ?? ""
    // Prompting here would overwrite a key that is present but unreadable, so
    // stop instead and say what is wrong.
    if apiKey.isEmpty, keychain.lastReadOutcome != .missing {
      markProblem("Transcription not started: the AssemblyAI key could not be read.", for: outputURL)
      fail(
        .transcription,
        log: "Could not read the AssemblyAI key from the Keychain. It is still stored; "
          + "this build was refused access. Open Keychain Access, find "
          + "\(Constants.keychainService), and allow RecordMeeting to use it.",
        meeting: outputURL)
      return
    }
    if apiKey.isEmpty {
      let added = SettingsWindow.promptForKey(keychain: keychain)
      if !added {
        Log.notice(.transcription, "No API key provided; skipping transcription")
        markProblem("Transcription not started: no AssemblyAI key. Set it up in Settings.", for: outputURL)
        return
      }
      apiKey = keychain.get(account: Constants.keychainAccountAssemblyAI) ?? ""
      if apiKey.isEmpty {
        markProblem("Transcription not started: the AssemblyAI key could not be read back.", for: outputURL)
        fail(.transcription, log: "API key could not be read back from Keychain",
             user: "Audio saved. Transcription did not start: the API key could not be read back.",
             meeting: outputURL)
        return
      }
    }
    await transcribe(outputURL: outputURL, language: language, apiKey: apiKey)
  }

  private func transcribe(outputURL: URL, language: String?, apiKey: String) async {
    succeededURL = nil
    let task = Task { [weak self] in
      guard let self else { return }
      let client = AssemblyAIClient(apiKey: apiKey)
      let transcriptURL = outputURL.diarizedTranscriptURL
      self.isTranscribing = true
      self.transcribingURL = outputURL
      self.problems[outputURL] = nil
      self.savedMeeting.apply(.transcriptionStarted, for: outputURL)
      defer {
        self.isTranscribing = false
        self.transcribingURL = nil
        self.transcriptionTask = nil
        self.recordingsRevision += 1
      }
      self.recorder.setTranscriptionStatus(TranscriptionStatusText.uploading)
      do {
        try await client.transcribe(
          audioURL: outputURL,
          language: language,
          outputURL: transcriptURL,
          progress: { [weak self] status in
            Task { @MainActor in
              self?.recorder.setTranscriptionStatus(status)
            }
          }
        )
        self.recorder.setTranscriptionStatus(nil)
        self.succeededURL = outputURL
        // No `await` between here and the `defer` above, so this publishes
        // in the same turn as `isTranscribing` and `transcribingURL`.
        self.readyMeeting = outputURL
        self.savedMeeting.apply(.transcriptReady, for: outputURL)
        Notifier.shared.transcriptReady(transcriptURL: transcriptURL)
      } catch is CancellationError {
        self.recorder.setTranscriptionStatus(nil)
        self.savedMeeting.apply(.transcriptionCancelled, for: outputURL)
        Log.notice(.transcription, "Transcription cancelled by user")
      } catch {
        if let urlError = error as? URLError, urlError.code == .cancelled {
          self.recorder.setTranscriptionStatus(nil)
          self.savedMeeting.apply(.transcriptionCancelled, for: outputURL)
          Log.notice(.transcription, "Transcription cancelled by user")
          return
        }
        self.recorder.setTranscriptionStatus(nil)
        self.markProblem("Transcription failed: \(error.localizedDescription)", for: outputURL)
        self.fail(.transcription, log: "Transcription failed: \(error.localizedDescription)",
                  user: "Audio saved. Transcription failed.", meeting: outputURL)
        Notifier.shared.transcriptionFailed(message: error.localizedDescription)
      }
    }
    transcriptionTask = task
    await task.value

    // Only on success of this run, for this meeting.
    if SummaryPreferences.autoSummarize(), succeededURL == outputURL {
      followOnNotesURL = outputURL
      await summarize(transcriptURL: outputURL.diarizedTranscriptURL)
      followOnNotesURL = nil
    }
  }

  /// True while an imported file is copied into the recordings folder, so a
  /// second import cannot start then. Not `@Published`: the menu observes
  /// `AppState`, and `canTranscribeFile` already guards the common case.
  private var isImporting = false

  /// The meeting the last transcription run succeeded for, read right after
  /// the run to decide whether to write notes.
  private var succeededURL: URL?

  private static let summarizingStatus = TranscriptionStatusText.writingNotes
}

enum Constants {
  static let keychainService = "se.niska.RecordMeeting"
  static let keychainAccountAssemblyAI = "assemblyai"
  static let recordingsDirName = "Recordings"
  static var recordingsDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(recordingsDirName)
  }
  /// Carbon key code for 'R'
  static let defaultHotkeyCode: UInt32 = 15
  /// cmdKey | optionKey | controlKey
  static let defaultHotkeyMods: UInt32 = (1 << 8) | (1 << 11) | (1 << 12)
}

