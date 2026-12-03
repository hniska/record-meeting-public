import AppKit
import RecordMeetingCore
import SwiftUI

/// The one home for every meeting: a searchable list on the left, the chosen
/// meeting on the right. The meeting being recorded sits at the top, and it
/// stays in the same place after Stop, while it is transcribed, and after.
///
/// This window observes `AppState` and `Recorder`, which is safe: the menu-
/// rebuild rule is about what the *menu* observes. It still never observes
/// `RecordingMeters` or `LiveDraft` at this level; only the live view's own
/// subviews do.
@MainActor
enum RecordingsWindow {
  private static var window: NSWindow?
  private static var observer: NSObjectProtocol?
  private static let selection = RecordingsSelection()

  /// Idempotent: a second call brings the window forward and, when `url` is
  /// given, selects that meeting.
  static func open(state: AppState, select url: URL?) {
    if let url { selection.selected = url }
    if let existing = window {
      existing.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let host = NSHostingController(
      rootView: RecordingsView(state: state, recorder: state.recorder, selection: selection))
    // The window is sized here, not by SwiftUI; see `SettingsWindow` for the
    // constraint loop the default sizing options can cause.
    host.sizingOptions = []
    let win = NSWindow(contentViewController: host)
    win.title = "Recordings"
    win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
    win.isReleasedWhenClosed = false
    win.setContentSize(NSSize(width: 980, height: 640))
    win.contentMinSize = NSSize(width: 640, height: 400)
    if !win.setFrameUsingName("RecordingsWindow") {
      win.center()
    }
    win.setFrameAutosaveName("RecordingsWindow")
    window = win
    // Drop the reference when the window closes, or `isReleasedWhenClosed =
    // false` keeps a whole view tree alive per open/close cycle.
    observer = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: win, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        window = nil
        if let token = observer { NotificationCenter.default.removeObserver(token) }
        observer = nil
      }
    }
    // The app is an accessory (`LSUIElement`), so without this the window
    // opens behind whatever the user is in.
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}

/// Which meeting the window shows. An object, so `open(select:)` can move a
/// window that is already open.
@MainActor
final class RecordingsSelection: ObservableObject {
  @Published var selected: URL?
}

private struct RecordingsView: View {
  @ObservedObject var state: AppState
  @ObservedObject var recorder: Recorder
  @ObservedObject var selection: RecordingsSelection
  @State private var query = ""
  @State private var isDropTargeted = false

  var body: some View {
    // Read in the body on every publish, never cached from `onAppear`; see
    // `RecentMeetingsMenu` for why.
    _ = state.recordingsRevision
    let all = MeetingLibrary.list(in: Constants.recordingsDirectory)
    let activity = state.activity
    let current = all.first { $0.audioURL == activity.recordingURL }
    let others = MeetingLibrary.filter(
      all.filter { $0.audioURL != activity.recordingURL }, query: query)
    let sections = MeetingLibrary.sections(others)

    return NavigationSplitView {
      VStack(spacing: 0) {
        List(selection: $selection.selected) {
          if let current {
            Section("Now") {
              MeetingRow(meeting: current, status: .resolve(current, activity: activity))
                .tag(current.audioURL)
                .contextMenu { meetingActions(current) }
            }
          }
          ForEach(sections) { section in
            Section(section.title) { rows(section.meetings, activity: activity) }
          }
          if others.isEmpty && !query.isEmpty {
            Text("No recordings match “\(query)”.")
              .foregroundColor(.secondary)
          }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search recordings")
        // ⌫ on the selected meeting, like Finder and Mail.
        .onDeleteCommand {
          if let url = selection.selected { delete(url) }
        }
        Divider()
        HStack {
          Button("Import Audio…") { importAudio() }
            .disabled(!state.canTranscribeFile)
          Spacer()
        }
        .padding(10)
      }
      .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
    } detail: {
      if let url = selection.selected, let meeting = all.first(where: { $0.audioURL == url }) {
        MeetingDetailView(meeting: meeting, state: state, recorder: recorder)
          .id(url)
      } else if all.isEmpty {
        EmptyLibraryView(state: state, recorder: recorder)
      } else {
        Text("Select a meeting.")
          .foregroundColor(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard state.canTranscribeFile, let url = AudioFileTypes.firstAccepted(in: urls) else {
        return false
      }
      Task { await state.transcribeFile(url) }
      return true
    } isTargeted: { isDropTargeted = $0 }
    // An overlay, so the frame cannot change the window's size.
    .overlay {
      if isDropTargeted && state.canTranscribeFile {
        RoundedRectangle(cornerRadius: 8)
          .strokeBorder(Color.accentColor, lineWidth: 2)
          .padding(4)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  private func rows(_ meetings: [Meeting], activity: MeetingActivity) -> some View {
    ForEach(meetings) { meeting in
      MeetingRow(
        meeting: meeting, status: .resolve(meeting, activity: activity),
        isSelected: selection.selected == meeting.audioURL,
        // Never for the meeting being recorded: its file is still open.
        onDelete: activity.recordingURL == meeting.audioURL ? nil : { delete(meeting.audioURL) })
        .tag(meeting.audioURL)
        .contextMenu { meetingActions(meeting) }
    }
  }

  /// Asks first (`DeleteRecordingPrompt`, Cancel is the default), then moves
  /// every file of the meeting to the Trash. Used by the row button, the
  /// context menu and the Delete key.
  private func delete(_ url: URL) {
    guard state.activity.recordingURL != url else { return }
    state.deleteRecording(url)
    if selection.selected == url, !FileManager.default.fileExists(atPath: url.path) {
      selection.selected = nil
    }
  }

  @ViewBuilder
  private func meetingActions(_ meeting: Meeting) -> some View {
    Button("Rename…") { state.renameMeeting(meeting.audioURL) }
    Button("Show in Finder") {
      NSWorkspace.shared.activateFileViewerSelecting([meeting.audioURL])
    }
    Divider()
    Button("Move to Trash…") { delete(meeting.audioURL) }
      .disabled(state.activity.recordingURL == meeting.audioURL)
  }

  private func importAudio() {
    if let url = AudioFilePicker.pick() {
      Task { await state.transcribeFile(url) }
    }
  }
}

private struct MeetingRow: View {
  let meeting: Meeting
  let status: MeetingStatus
  var isSelected = false
  /// Nil when the meeting cannot be deleted (it is being recorded).
  var onDelete: (() -> Void)?
  @State private var isHovering = false

  var body: some View {
    HStack(spacing: 6) {
      VStack(alignment: .leading, spacing: 3) {
        Text(meeting.title())
          .font(.body.weight(.medium))
          .lineLimit(2)
        if meeting.customTitle != nil {
          Text(meeting.dateTitle())
            .font(.caption)
            .foregroundColor(.secondary)
        }
        // No badge for the normal state, so a row that needs a look stands out.
        if !status.isQuietInList {
          StatusBadge(status: status)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityValue(status.isQuietInList ? status.title : "")
      Spacer(minLength: 0)
      // Shown on hover and on the selected row, so the list stays calm.
      // Always in the layout (only hidden), so the title never jumps.
      if let onDelete {
        Button(action: onDelete) {
          Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .help("Move this meeting to the Trash")
        .accessibilityLabel("Move \(meeting.title()) to the Trash")
        .opacity(isHovering || isSelected ? 1 : 0)
      }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
  }
}

/// A meeting's state as text plus a symbol, so it never depends on color.
struct StatusBadge: View {
  let status: MeetingStatus

  var body: some View {
    Label(status.title, systemImage: symbol)
      .font(.caption)
      .foregroundColor(color)
  }

  private var symbol: String {
    switch status {
    case .recording: return "record.circle.fill"
    case .paused: return "pause.circle.fill"
    case .transcribing: return "arrow.triangle.2.circlepath"
    case .transcriptReady: return "checkmark.circle"
    case .audioSaved: return "waveform"
    case .needsAttention: return "exclamationmark.triangle.fill"
    }
  }

  private var color: Color {
    switch status {
    case .recording: return .red
    case .paused, .needsAttention: return .orange
    case .transcribing: return .accentColor
    case .transcriptReady: return .green
    case .audioSaved: return .secondary
    }
  }
}

private struct EmptyLibraryView: View {
  @ObservedObject var state: AppState
  @ObservedObject var recorder: Recorder

  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: "waveform")
        .font(.largeTitle)
        .foregroundColor(.secondary)
        .accessibilityHidden(true)
      Text("No recordings yet").font(.headline)
      Text("A recording captures your microphone and the sound from other apps. "
           + "macOS asks for permission the first time.")
        .font(.callout)
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
      HStack {
        Button("Start Recording") {
          Task { await state.startRecording() }
        }
        .buttonStyle(.borderedProminent)
        .disabled(recorder.isRecording)
        Button("Import Audio…") {
          if let url = AudioFilePicker.pick() {
            Task { await state.transcribeFile(url) }
          }
        }
        .disabled(!state.canTranscribeFile)
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Which text the Transcript tab shows when a meeting has both.
private enum TranscriptVersion: String, CaseIterable, Identifiable {
  case final, draft
  var id: String { rawValue }
  var title: String {
    switch self {
    case .final: return "Final transcript"
    case .draft: return "Live draft"
    }
  }
}

/// One meeting. The same layout before and after Stop: the header says what
/// state it is in, and the body shows the live tiers while recording and the
/// saved files after.
private struct MeetingDetailView: View {
  let meeting: Meeting
  @ObservedObject var state: AppState
  /// Observed for `transcriptionStatus` (the upload/poll progress). Only
  /// changes when the status text changes.
  @ObservedObject var recorder: Recorder

  /// Nil until the user or the draft pins a choice; see `pinDraftIfNeeded`.
  @State private var chosenVersion: TranscriptVersion?
  @State private var language = MeetingLanguage.current()
  @State private var showDetails = false
  /// What the last Continue in… prepared, shown until dismissed.
  @State private var handoffFeedback: String?
  /// One player per meeting: the list gives this view a new `.id` for each
  /// meeting, so a new meeting always starts with a new player.
  @StateObject private var player = MeetingPlayer()

  private var status: MeetingStatus { .resolve(meeting, activity: state.activity) }
  private var isLive: Bool { status == .recording || status == .paused }

  private var version: TranscriptVersion {
    if let chosenVersion {
      switch chosenVersion {
      case .draft where meeting.hasLiveDraft: return .draft
      case .final where meeting.hasTranscript: return .final
      default: break
      }
    }
    return meeting.hasTranscript ? .final : .draft
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if case .needsAttention(let problem) = status {
        problemBanner(problem)
      }
      if status == .transcribing || isWritingFollowOnNotes {
        progressBanner
      }
      Divider()
      content
        // An overlay, not a row in the VStack: text that can grow in height
        // inside the split view pushed its minimum size, AppKit grew the window
        // to the screen height, and the list and the detail went blank.
        .overlay(alignment: .bottom) { handoffOverlay }
      // Not during a recording: the file is still being written.
      if !isLive {
        Divider()
        MeetingPlayerBar(player: player)
      }
    }
    .task(id: handoffFeedback) {
      // Long enough to read, then out of the way.
      guard handoffFeedback != nil else { return }
      try? await Task.sleep(nanoseconds: 12_000_000_000)
      if !Task.isCancelled { handoffFeedback = nil }
    }
    // By `isLive`, so a meeting that stops recording here gets its player.
    .task(id: isLive) {
      if !isLive { player.load(meeting.audioURL) }
    }
    .onDisappear { player.stop() }
    .onAppear(perform: pinDraftIfNeeded)
    .onChange(of: meeting.hasLiveDraft) { pinDraftIfNeeded() }
  }

  @ViewBuilder
  private var handoffOverlay: some View {
    if let handoffFeedback {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "info.circle")
          .foregroundColor(.accentColor)
          .accessibilityHidden(true)
        Text(handoffFeedback)
          .font(.callout)
          .lineLimit(3)
          .help(handoffFeedback)
        Spacer(minLength: 8)
        Button("Dismiss") { self.handoffFeedback = nil }
      }
      .padding(10)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
      .padding(12)
    }
  }

  /// Someone reading the draft while the final transcript is made must not
  /// be moved away from it when the transcript arrives. A meeting that is
  /// already complete when opened shows the final transcript.
  private func pinDraftIfNeeded() {
    if chosenVersion == nil, !meeting.hasTranscript, meeting.hasLiveDraft {
      chosenVersion = .draft
    }
  }

  // MARK: - Header

  private var header: some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        // One line: a title that wraps can grow the split view; see CLAUDE.md.
        Text(meeting.title())
          .font(.title2.weight(.semibold))
          .lineLimit(1)
          .help(meeting.title())
          .contextMenu {
            Button("Rename…") { state.renameMeeting(meeting.audioURL) }
          }
        HStack(spacing: 10) {
          StatusBadge(status: status)
          // In its own view: the meters publish ten times a second.
          if isLive { LiveClock(meters: recorder.meters) }
          if state.summarizingURL == meeting.audioURL {
            Label("Writing notes", systemImage: "sparkles")
              .font(.caption)
              .foregroundColor(.accentColor)
          }
        }
      }
      Spacer()
      if isLive {
        Button(recorder.isPaused ? "Resume" : "Pause") { state.togglePause() }
        Button("Stop") { Task { await state.stopRecording() } }
          .buttonStyle(.borderedProminent)
          .tint(.red)
      } else {
        // Secondary on purpose: Continue in… is the next step most people want.
        HeaderPlayButton(player: player)
        continueIn
      }
      Menu {
        Button("Rename…") { state.renameMeeting(meeting.audioURL) }
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([meeting.audioURL])
        }
        if TranscribeAgain.isOffered(status: status, hasTranscript: meeting.hasTranscript) {
          Button("Transcribe Again…") { transcribeAgain() }
            .disabled(!state.canTranscribeFile)
        }
        Divider()
        Button("Move to Trash…") { state.deleteRecording(meeting.audioURL) }
          .disabled(isLive)
      } label: {
        Image(systemName: "ellipsis.circle")
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .accessibilityLabel("Meeting actions")
      .help("More actions for this meeting")
    }
    .padding(.horizontal, 16)
    .padding(.top, 12)
    .padding(.bottom, 10)
  }

  /// Asks first, because this replaces the transcript. The answer also goes
  /// to `language`, so Retry after a failure uses the same language.
  private func transcribeAgain() {
    guard let chosen = TranscribeAgainPrompt.ask(
      writesNotes: SummaryPreferences.autoSummarize(),
      hasNotes: FileManager.default.fileExists(atPath: meeting.audioURL.notesURL.path))
    else { return }
    language = chosen
    Task { await state.createTranscript(for: meeting.audioURL, language: chosen.code) }
  }

  /// The next step once there is final text: hand the meeting to an assistant.
  /// Prominent, because it is what most people want after a transcript. With
  /// only a draft, Create Transcript is the prominent action, so this is not.
  @ViewBuilder
  private var continueIn: some View {
    // The final transcript while it is being made would be the old one or
    // none, so wait for the transcription to finish.
    if status != .transcribing, let source = HandoffSource.best(for: meeting.audioURL) {
      let menu = Menu {
        Section(source.isDraft
                ? "Includes the live draft (not the final transcript) and instructions for meeting notes."
                : "Includes the final transcript and instructions for meeting notes.") {
          ContinueInItems(transcriptURL: source.url) { handoffFeedback = $0 }
        }
      } label: {
        Label("Continue in…", systemImage: "arrow.up.forward.app")
      }
      .menuStyle(.button)
      .controlSize(.large)
      .fixedSize()
      .help("Open this meeting in Claude or ChatGPT to write notes, find action items or ask questions")
      if source.isDraft {
        menu.buttonStyle(.bordered)
      } else {
        menu.buttonStyle(.borderedProminent).tint(.accentColor)
      }
    }
  }

  // MARK: - Banners

  /// Says what succeeded first, then what failed, then what to do.
  private func problemBanner(_ problem: String) -> some View {
    let info = TranscriptionProblem(message: problem, transcriptKept: meeting.hasTranscript)
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundColor(.orange)
          .accessibilityHidden(true)
        Text(info.headline)
          .font(.callout.weight(.semibold))
        Spacer()
        // One prominent action: what can solve this problem.
        if info.needsKeySetup {
          Button("Set Up Transcription…") {
            SettingsWindow.open(keychain: state.keychain, live: state.live, section: .transcription)
          }
          .buttonStyle(.borderedProminent)
          retryButton
        } else {
          retryButton.buttonStyle(.borderedProminent)
        }
        Button("Dismiss") { state.dismissProblem(for: meeting.audioURL) }
      }
      DisclosureGroup("Show Details", isExpanded: $showDetails) {
        Text(problem)
          .font(.caption)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.caption)
    }
    .padding(10)
    .background(Color.orange.opacity(0.12))
  }

  private var retryButton: some View {
    Button("Retry") {
      Task { await state.createTranscript(for: meeting.audioURL, language: language.code) }
    }
    .disabled(!state.canTranscribeFile)
  }

  /// Notes that continue this meeting's transcription, so they are the last
  /// step of the banner. Notes the user asked for show on the Notes tab.
  private var isWritingFollowOnNotes: Bool {
    state.summarizingURL == meeting.audioURL && state.followOnNotesURL == meeting.audioURL
  }

  private var progressBanner: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text("Audio saved. " + TranscriptionSteps.text(
        status: isWritingFollowOnNotes ? TranscriptionStatusText.writingNotes : recorder.transcriptionStatus,
        writesNotes: isWritingFollowOnNotes || SummaryPreferences.autoSummarize()))
        .font(.callout)
      Spacer()
      Button("Cancel") {
        if isWritingFollowOnNotes {
          state.cancelSummary()
        } else {
          state.cancelTranscription()
        }
      }
    }
    .padding(10)
    .background(Color.accentColor.opacity(0.08))
  }

  // MARK: - Content

  @ViewBuilder
  private var content: some View {
    if isLive {
      LiveMeetingView(
        recorder: state.recorder, live: state.live,
        draft: state.live.draft, notes: state.liveNotes, cards: state.liveCards,
        cleaner: state.liveCleaner,
        onSetLiveNoteMode: { mode in
          SummaryPreferences.setLiveNoteMode(mode)
          state.liveNoteModeChanged()
        })
    } else if meeting.hasTranscript || meeting.hasLiveDraft {
      VStack(alignment: .leading, spacing: 0) {
        if !meeting.hasTranscript {
          HStack(spacing: 8) {
            Text("Live draft, made on this Mac while recording. The final transcript has speakers and fewer errors.")
              .font(.caption)
              .foregroundColor(.secondary)
            Spacer()
            if status != .transcribing { createTranscriptControls }
          }
          .padding(.horizontal, 12)
          .padding(.top, 8)
        }
        let url = version == .final
          ? meeting.audioURL.diarizedTranscriptURL : meeting.audioURL.liveTranscriptURL
        TranscriptViewerView(
          fileURL: url, state: state, embedded: true, player: player,
          transcriptAccessory: meeting.hasTranscript && meeting.hasLiveDraft
            ? AnyView(versionPicker) : nil)
          .id(url)
      }
    } else {
      AudioOnlyView {
        if status != .transcribing { createTranscriptControls }
      }
    }
  }

  /// In the toolbar of the Transcript tab, because it changes only that tab.
  private var versionPicker: some View {
    Picker("Transcript", selection: Binding(
      get: { version }, set: { chosenVersion = $0 }
    )) {
      ForEach(TranscriptVersion.allCases) { Text($0.title).tag($0) }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
    .help(version == .final
          ? "Final transcript: AssemblyAI, with speakers"
          : "Live draft: made on this Mac while recording")
  }

  /// Uses the language chosen here, which starts as the remembered default.
  private var createTranscriptControls: some View {
    HStack(spacing: 6) {
      Picker("Language", selection: $language) {
        ForEach(MeetingLanguage.allCases) { Text($0.title).tag($0) }
      }
      .fixedSize()
      Button("Create Transcript") {
        Task { await state.createTranscript(for: meeting.audioURL, language: language.code) }
      }
      .buttonStyle(.borderedProminent)
      .disabled(!state.canTranscribeFile)
      .help(state.canTranscribeFile
            ? "Send the audio to AssemblyAI for a transcript with speakers"
            : "Another transcription is running. Try again when it is done.")
    }
  }
}

/// Uses the bar at the bottom of the meeting, so there is one player.
private struct HeaderPlayButton: View {
  @ObservedObject var player: MeetingPlayer

  var body: some View {
    Button {
      player.togglePlay()
    } label: {
      Image(systemName: player.isPlaying ? "pause.circle" : "play.circle")
        .font(.title3)
    }
    .buttonStyle(.borderless)
    .disabled(!player.isReady)
    .help("Play or pause the recording (Space)")
    .accessibilityLabel(player.isPlaying ? "Pause Audio" : "Play Audio")
  }
}

/// A meeting with audio and nothing else yet. The player bar below it plays
/// the audio.
private struct AudioOnlyView<Actions: View>: View {
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    VStack(spacing: 12) {
      Text("No transcript yet").font(.headline)
      Text("The audio is saved. Create a transcript to read, search and share this meeting. "
           + "The audio file is sent to AssemblyAI.")
        .font(.callout)
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 400)
      actions()
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
