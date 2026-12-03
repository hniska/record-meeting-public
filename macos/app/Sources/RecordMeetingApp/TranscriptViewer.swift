import AppKit
import RecordMeetingCore
import SwiftUI

/// Represents one line of a diarized transcript.
struct Utterance: Identifiable, Hashable {
  let id = UUID()
  var speakerLabel: String     // e.g. "SPEAKER_A" or "Anna"
  let timestamp: String        // "HH:MM:SS"
  let text: String
}

/// Which side of the transcript window is showing.
///
/// Always the same four tabs, in the same order, live or saved. A tab with
/// nothing to show says why and what to do, rather than disappearing.
private enum ViewerTab: String, CaseIterable, Identifiable {
  case transcript, notes, cards, speakers
  var id: String { rawValue }
  var title: String {
    switch self {
    case .transcript: return "Transcript"
    case .notes: return "Notes"
    case .cards: return "Highlights"
    case .speakers: return "Speakers"
    }
  }
}

struct TranscriptViewerView: View {
  let fileURL: URL
  @ObservedObject var state: AppState
  /// Inside the recordings window, which sets its own size.
  var embedded = false
  /// Owned by the window that shows this view, so a switch between the final
  /// transcript and the draft does not stop the audio. Not observed here: the
  /// bar and `PlayingLineMark` observe it, and this list stays as it is.
  let player: MeetingPlayer
  /// Shown on the Transcript tab: the Final / Draft switch, which changes only
  /// that tab.
  var transcriptAccessory: AnyView?
  @State private var tab: ViewerTab = .transcript
  @State private var notesText: String?
  /// True when the notes shown are the rolling notes saved at Stop, because
  /// no notes were written from the final transcript yet.
  @State private var notesAreRolling = false
  @State private var notesBlocks: [NotesBlock] = []
  @State private var cardsDeck: CardDeck?
  @State private var utterances: [Utterance] = []
  @State private var speakerStats: [SpeakerTalkTime] = []
  @State private var speakerStatsEstimated = false
  @State private var plainText: String?
  @State private var rawText: String = ""
  @State private var renaming: Utterance.ID?
  @State private var newName: String = ""
  @State private var saveError: String?
  @State private var query: String = ""

  @State private var audioURL: URL?
  @FocusState private var searchIsFocused: Bool


  private var filteredUtterances: [Utterance] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return utterances }
    return utterances.filter {
      $0.text.localizedCaseInsensitiveContains(needle) ||
      $0.speakerLabel.localizedCaseInsensitiveContains(needle) ||
      SpeakerDisplay.name($0.speakerLabel).localizedCaseInsensitiveContains(needle)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Picker("", selection: $tab) {
        ForEach(ViewerTab.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(.horizontal, 12)
      .padding(.top, 8)

      HStack(spacing: 8) {
        if tab == .transcript {
          transcriptAccessory
          Image(systemName: "magnifyingglass")
            .foregroundColor(.secondary)
          TextField("Search", text: $query)
            .textFieldStyle(.plain)
            .focused($searchIsFocused)
          if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("\(filteredUtterances.count) of \(utterances.count)")
              .font(.caption)
              .foregroundColor(.secondary)
          }
        } else if tab == .notes {
          notesToolbar
        }
        Spacer()
        // One position and one label style on every tab, as in the live view.
        if tab == .transcript {
          CopyFeedbackButton(
            title: "Copy Transcript",
            help: "Copy the whole transcript. To hand it to an assistant, use Continue in…"
          ) { copyAll(); return true }
        } else if tab == .notes, notesText != nil {
          CopyFeedbackButton(title: "Copy Notes", help: "Copy the meeting notes as Markdown") {
            copyNotes(); return true
          }
        } else if tab == .cards, cardsDeck?.visible.isEmpty == false {
          CopyFeedbackButton(title: "Copy Highlights", help: "Copy the visible highlights as text") {
            copyCards(); return true
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)

      Divider()

      if tab == .notes {
        notesBody
      } else if tab == .speakers {
        speakersBody
      } else if tab == .cards {
        cardsBody
      } else if utterances.isEmpty, let plain = plainText {
        // Transcript has no [SPEAKER_X] HH:MM:SS lines (e.g. diarization
        // unavailable for the detected language) — show the raw text rather
        // than a blank window.
        ScrollView {
          Text(plain)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
      } else {
        let lines = filteredUtterances
        let runStarts = SpeakerDisplay.runStarts(lines.map(\.speakerLabel))
        let colors = SpeakerDisplay.colorIndices(
          labels: utterances.map(\.speakerLabel), paletteSize: Self.speakerPalette.count)
        List(Array(lines.enumerated()), id: \.element.id) { index, u in
          HStack(alignment: .top, spacing: 12) {
            // A fixed column, so the text lines up when the label is not shown.
            // A VStack and not a Group: a Group gives its frame to its children,
            // and with no child the column would have no width.
            VStack(alignment: .leading, spacing: 0) {
              if runStarts[index] {
                Button {
                  renaming = u.id
                  newName = u.speakerLabel
                } label: {
                  Text(SpeakerDisplay.name(u.speakerLabel))
                    .font(.body.weight(.semibold))
                    .foregroundColor(Self.speakerPalette[colors[u.speakerLabel] ?? 0])
                    .lineLimit(1)
                }
                .buttonStyle(HoverHighlightButtonStyle())
                .help("Rename this speaker")
              }
            }
            .frame(width: 110, alignment: .leading)

            if audioURL != nil {
              Button {
                togglePlayback(for: u)
              } label: {
                HStack(spacing: 4) {
                  Text(u.timestamp)
                    .font(.body.monospacedDigit())
                    .foregroundColor(.secondary)
                  PlayingLineMark(player: player, seconds: Timestamp.seconds(from: u.timestamp))
                }
              }
              .buttonStyle(HoverHighlightButtonStyle())
              .help("Play the recording from this point")
            } else {
              Text(u.timestamp)
                .font(.body.monospacedDigit())
                .foregroundColor(.secondary)
            }

            Text(u.text)
              .multilineTextAlignment(.leading)
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
          }
          .padding(.vertical, 2)
          .padding(.top, runStarts[index] ? 4 : 0)
        }
        .listStyle(.plain)
      }

      if let err = saveError {
        Text(err).foregroundColor(.red).padding(8)
      }
    }
    .frame(minWidth: embedded ? 360 : 640, minHeight: embedded ? 200 : 480)
    .onAppear(perform: load)
    // Transcribe Again rewrites the file under this view, and `.id(url)` does
    // not change. These reload in place, so the tab and the player stay.
    .onChange(of: state.transcribingURL) { old, new in
      if TranscribeAgain.workFinished(for: fileURL, was: old, is: new) { load() }
    }
    .onChange(of: state.summarizingURL) { old, new in
      if TranscribeAgain.workFinished(for: fileURL, was: old, is: new) { loadNotes() }
    }
    // Not `.hidden()`: a hidden button can lose its keyboard shortcut.
    .background {
      Button("Find") {
        tab = .transcript
        // The field exists only on the Transcript tab, so focus it after the
        // tab has changed.
        DispatchQueue.main.async { searchIsFocused = true }
      }
      .keyboardShortcut("f", modifiers: .command)
      .opacity(0)
      .frame(width: 0, height: 0)
      .accessibilityHidden(true)
    }
    .sheet(item: bindingForRenaming()) { utt in
      RenameSheet(
        currentLabel: utt.speakerLabel,
        onCancel: { renaming = nil },
        onCommit: { name in
          rename(originalLabel: utt.speakerLabel, to: name)
          renaming = nil
        }
      )
    }
  }

  /// Colors that do not mean anything else in this app. Red, orange and green
  /// are for states. The name always says who it is, so color is not the only
  /// signal.
  private static let speakerPalette: [Color] = [
    .blue, .purple, .teal, .indigo, .pink, .cyan, .brown, .mint,
  ]

  /// Summarize / Regenerate, shown instead of the search field. With no notes,
  /// the empty tab has the Generate Notes button.
  @ViewBuilder
  private var notesToolbar: some View {
    if notesAreRolling {
      Text("Written during the recording")
        .font(.caption)
        .foregroundColor(.secondary)
    }
    let availability = notesAvailability
    if availability.offersButton, notesText != nil {
      Button {
        Task {
          await state.summarize(transcriptURL: fileURL)
          loadNotes()
        }
      } label: {
        Label(notesAreRolling ? "Generate Notes" : "Regenerate", systemImage: "sparkles")
          .font(.caption)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(!state.canSummarize || !availability.canGenerate)
      .help(generateHelp(availability))
    }
  }

  /// Why the button is disabled, or what it does.
  private func generateHelp(_ availability: NotesAvailability) -> String {
    if !availability.canGenerate { return "Notes are written from the final transcript" }
    if !state.canSummarize { return "Notes for another meeting are being written. Try again when that is done." }
    return "Write the meeting notes with the locally installed Claude Code"
  }

  /// Per meeting: a different meeting that is being summarized does not change
  /// this one.
  private var isSummarizingThisMeeting: Bool {
    state.summarizingURL?.isSameRecording(as: fileURL) ?? false
  }

  private var isFinalTranscript: Bool {
    fileURL.lastPathComponent.hasSuffix(".diarized.txt")
  }

  /// Read in `body`, so a Claude Code installed while the window is open is
  /// found the next time the tab is drawn. A few `stat` calls, no process.
  private var notesAvailability: NotesAvailability {
    let override = SummaryPreferences.cliPath()
    return NotesAvailability.resolve(
      executable: ClaudeCodeClient.locateExecutable(override: override),
      cliPathOverride: override,
      isFinalTranscript: isFinalTranscript)
  }

  @ViewBuilder
  private var notesBody: some View {
    if isSummarizingThisMeeting {
      VStack(spacing: 8) {
        ProgressView()
        Text("Writing notes with Claude Code…").foregroundColor(.secondary)
        Button("Cancel") { state.cancelSummary() }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if notesText == nil {
      let availability = notesAvailability
      VStack(spacing: 8) {
        Image(systemName: "sparkles")
          .font(.largeTitle)
          .foregroundColor(.secondary)
        Text("No notes yet").font(.headline)
        Text(availability.explanation)
          .font(.callout)
          .foregroundColor(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 360)
        HStack {
          if availability.offersButton {
            Button("Generate Notes") {
              Task {
                await state.summarize(transcriptURL: fileURL)
                loadNotes()
              }
            }
            .disabled(!state.canSummarize || !availability.canGenerate)
            .help(generateHelp(availability))
          } else if availability == .cliMissing {
            Link("Get Claude Code", destination: NotesAvailability.installURL)
          }
          Button("Set Up Notes…") {
            SettingsWindow.open(keychain: state.keychain, live: state.live, section: .notes)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      NotesView(blocks: notesBlocks, onSeek: audioURL == nil ? nil : { seek(to: $0) })
    }
  }

  @ViewBuilder
  private var speakersBody: some View {
    if speakerStats.isEmpty {
      emptyState(
        "Speaker data is not available",
        "Talk time per speaker comes from a transcript with speaker lines. "
          + "This transcript has none.")
    } else {
      speakersList
    }
  }

  private func emptyState(_ title: String, _ message: String) -> some View {
    VStack(spacing: 8) {
      Text(title).font(.headline)
      Text(message)
        .font(.callout)
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var speakersList: some View {
    List {
      if let summary = SpeakerNaming.progress(labels: speakerStats.map(\.label)).summary {
        Text(summary)
          .font(.caption)
          .foregroundColor(.secondary)
      }
      ForEach(speakerStats) { row in
        HStack(spacing: 12) {
          Text(SpeakerDisplay.name(row.label))
            .font(.system(.body, design: .monospaced).weight(.semibold))
            .frame(width: 140, alignment: .leading)
            .lineLimit(1)
          ProgressView(value: row.share)
            .progressViewStyle(.linear)
          Text("\(Int((row.share * 100).rounded())) %")
            .font(.system(.body, design: .monospaced))
            .frame(width: 48, alignment: .trailing)
          Text(ElapsedFormat.string(from: row.seconds.rounded()))
            .font(.system(.body, design: .monospaced))
            .foregroundColor(.secondary)
            .frame(width: 72, alignment: .trailing)
          Text(row.turns == 1 ? "1 turn" : "\(row.turns) turns")
            .font(.caption)
            .foregroundColor(.secondary)
            .frame(width: 64, alignment: .trailing)
          // A label can be missing from the lines when the line counts differ
          // (see `SpeakerStats.relabel`). Then there is nothing to rename.
          if let line = utterances.first(where: { $0.speakerLabel == row.label }) {
            Button {
              renaming = line.id
              newName = line.speakerLabel
            } label: {
              Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .frame(width: 20)
            .help("Rename this speaker")
            .accessibilityLabel("Rename \(SpeakerDisplay.name(row.label))")
          } else {
            Color.clear.frame(width: 20, height: 1)
          }
        }
        .padding(.vertical, 2)
      }
      if speakerStatsEstimated {
        Text("Approximate: based on start times only, so pauses count as speech.")
          .font(.caption)
          .foregroundColor(.secondary)
      }
    }
    .listStyle(.plain)
  }

  /// Exact figures come from `.utterances.json`, which only belongs to the
  /// accurate transcript. A live draft, or a transcript made before the file
  /// existed, gets an estimate from the start times. Names always come from
  /// the lines on screen, because a rename rewrites only the transcript.
  private func loadSpeakerStats() {
    let isAccurate = fileURL.lastPathComponent.hasSuffix(".diarized.txt")
    if isAccurate,
      let data = try? Data(contentsOf: fileURL.utterancesURL),
      let timed = try? JSONDecoder().decode([TimedUtterance].self, from: data)
    {
      speakerStats = SpeakerStats.compute(
        SpeakerStats.relabel(timed, with: utterances.map(\.speakerLabel)))
      speakerStatsEstimated = false
    } else {
      speakerStats = SpeakerStats.estimate(starts: utterances.compactMap { u in
        Timestamp.seconds(from: u.timestamp).map { (label: u.speakerLabel, startSeconds: $0) }
      })
      speakerStatsEstimated = true
    }
  }

  @ViewBuilder
  private var cardsBody: some View {
    let visible = cardsDeck?.visible ?? []
    if cardsDeck == nil {
      emptyState(
        "No highlights for this meeting",
        "Highlights are decisions, action items, risks, blockers and questions, "
          + "found in the live transcript while you record. To get them next time, "
          + "choose Highlights under Settings › Notes & Highlights.")
    } else if visible.isEmpty {
      emptyState("No highlights found", "Nothing in this meeting was confirmed as a highlight.")
    } else {
      List {
        ForEach(CardGroups.byKind(visible)) { group in
          Section(group.title) {
            ForEach(group.cards) { card in
              CardRow(card: card, showsKind: false, onSeek: audioURL == nil ? nil : { seek(to: $0) })
            }
          }
        }
      }
      .listStyle(.plain)
    }
  }

  /// The notes from the final transcript, or else the rolling notes saved
  /// when the recording stopped.
  private func loadNotes() {
    func read(_ url: URL) -> String? {
      guard let text = try? String(contentsOf: url, encoding: .utf8),
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      return text
    }
    if let text = read(fileURL.notesURL) {
      notesText = text
      notesAreRolling = false
    } else if let text = read(fileURL.rollingNotesURL) {
      notesText = text
      notesAreRolling = true
    } else {
      notesText = nil
      notesAreRolling = false
    }
    notesBlocks = notesText.map(NotesMarkdown.blocks(from:)) ?? []
  }

  /// Cards are written by `LiveCardExtractor` as ISO 8601 dates, so both sides
  /// must agree: this decoder and that encoder both use
  /// `JSONDecoder.dateDecodingStrategy = .iso8601` / `.dateEncodingStrategy = .iso8601`.
  private func loadCards() {
    let url = fileURL.cardsURL
    guard let data = try? Data(contentsOf: url) else {
      cardsDeck = nil
      return
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    cardsDeck = try? decoder.decode(CardDeck.self, from: data)
  }

  private func copyCards() {
    let lines = (cardsDeck?.visible ?? []).map { card -> String in
      var line = "\(card.kind.title.uppercased())  "
      if let startSeconds = card.startSeconds {
        line += "\(Timestamp.string(from: startSeconds))  "
      }
      line += card.text
      let trailer = [card.owner, card.due].compactMap { $0 }.joined(separator: " · ")
      if !trailer.isEmpty {
        line += " — \(trailer)"
      }
      return line
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
  }

  private func copyNotes() {
    guard let notesText else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(notesText, forType: .string)
  }

  /// Play the recording from a point quoted in the notes or a highlight.
  private func seek(to seconds: Double) {
    player.seek(to: seconds)
  }

  private func bindingForRenaming() -> Binding<Utterance?> {
    Binding(
      get: { utterances.first { $0.id == renaming } },
      set: { _ in renaming = nil }
    )
  }

  private func load() {
    do {
      let text = try String(contentsOf: fileURL, encoding: .utf8)
      rawText = text
      utterances = TranscriptParser.parse(text: text)
      plainText = utterances.isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : nil
      saveError = nil
    } catch {
      saveError = "Could not read \(fileURL.lastPathComponent): \(error.localizedDescription)"
    }
    resolveAudioURL()
    loadSpeakerStats()
    loadNotes()
    loadCards()
  }

  private func resolveAudioURL() {
    audioURL = fileURL.candidateAudioURLs.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  private func copyAll() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(rawText, forType: .string)
  }

  private func togglePlayback(for u: Utterance) {
    guard let seconds = Timestamp.seconds(from: u.timestamp) else { return }
    player.toggleLine(at: seconds)
  }

  private func rename(originalLabel: String, to newLabel: String) {
    let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != originalLabel else { return }
    // '[' and ']' delimit the speaker marker; allowing them would corrupt the
    // line format and break future matching/renames.
    guard !trimmed.contains("["), !trimmed.contains("]") else {
      saveError = "Speaker name can't contain '[' or ']'."
      return
    }

    do {
      try TranscriptParser.renameSpeaker(in: fileURL, from: originalLabel, to: trimmed)
      // Re-read from disk so the view reflects exactly what was written, and
      // doesn't diverge if the rewrite happened to match nothing.
      load()
    } catch {
      saveError = "Save failed: \(error.localizedDescription)"
    }
  }
}

private struct RenameSheet: View {
  let currentLabel: String
  let onCancel: () -> Void
  let onCommit: (String) -> Void
  @State private var value: String = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Rename speaker").font(.headline)
      Text("Give \(SpeakerDisplay.name(currentLabel)) a real name. All lines from this speaker change.")
        .font(.callout)
        .foregroundColor(.secondary)
      TextField("e.g. Anna", text: $value)
        .textFieldStyle(.roundedBorder)
        .onSubmit { onCommit(value) }
      HStack {
        Spacer()
        Button("Cancel", action: onCancel)
        Button("Rename") { onCommit(value) }
          .keyboardShortcut(.defaultAction)
          .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20)
    .frame(width: 360)
    // A file label such as SPEAKER_A is not a name to edit.
    .onAppear { value = SpeakerDisplay.isPlaceholder(currentLabel) ? "" : currentLabel }
  }
}

/// A transcript outside the recordings folder, in its own window. It owns the
/// player that the recordings window otherwise owns.
private struct StandaloneTranscriptView: View {
  let fileURL: URL
  @ObservedObject var state: AppState
  @StateObject private var player = MeetingPlayer()

  private var audioURL: URL? {
    fileURL.candidateAudioURLs.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  var body: some View {
    VStack(spacing: 0) {
      TranscriptViewerView(fileURL: fileURL, state: state, player: player)
      if audioURL != nil {
        Divider()
        MeetingPlayerBar(player: player)
      }
    }
    .onAppear {
      if let audioURL { player.load(audioURL) }
    }
    .onDisappear { player.stop() }
  }
}

@MainActor
enum TranscriptWindow {
  private static var windows: [URL: NSWindow] = [:]
  private static var observers: [URL: NSObjectProtocol] = [:]

  static func open(fileURL: URL) {
    if let existing = windows[fileURL] {
      existing.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    guard let state = AppState.shared else {
      Log.error(.app, "Cannot open \(fileURL.lastPathComponent): no app state yet")
      return
    }
    let host = NSHostingController(
      rootView: StandaloneTranscriptView(fileURL: fileURL, state: state))
    let win = NSWindow(contentViewController: host)
    win.title = fileURL.lastPathComponent
    win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
    win.isReleasedWhenClosed = false
    win.setContentSize(NSSize(width: 760, height: 520))
    win.center()
    windows[fileURL] = win
    // Drop our reference when the window closes so it deallocates and a later
    // reopen rebuilds the view from the current file (not stale in-memory data).
    observers[fileURL] = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: win, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        windows[fileURL] = nil
        if let token = observers[fileURL] {
          NotificationCenter.default.removeObserver(token)
        }
        observers[fileURL] = nil
      }
    }
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}
