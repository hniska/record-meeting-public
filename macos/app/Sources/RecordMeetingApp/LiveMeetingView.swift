import AppKit
import RecordMeetingCore
import SwiftUI

/// The meeting being recorded, as the recordings window shows it: the live
/// draft, the rolling notes and the highlights, in the same tabs a saved
/// meeting has.
///
/// It reads the in-memory objects rather than a file, because during a
/// recording there is no file yet: the draft lives in `LiveDraft.transcript`,
/// and the rolling summary lives in `LiveSummarizer` until `stopRecording()`
/// saves it as `.rolling-notes.md`. That is also why `TranscriptViewer` cannot
/// be reused here: it reads from a URL. The renderer (`NotesView`) is shared.
///
/// Nothing here is observable by the menu. `MenuBarExtra` in `.menu` style
/// rebuilds its `NSMenu` whenever an object `MenuContent` observes publishes,
/// and the rebuild closes the menu under the pointer, so this view adds no
/// `@Published` property to `AppState` or `Recorder`.
private enum ReaderTab: String, CaseIterable, Identifiable {
  case draft, notes, cards, speakers
  var id: String { rawValue }
  /// The same names, in the same order, as a saved meeting's tabs.
  var title: String {
    switch self {
    case .draft: return "Transcript"
    case .notes: return "Notes"
    case .cards: return "Highlights"
    case .speakers: return "Speakers"
    }
  }
}

/// The Draft tab's Raw / Cleaned switch. Cleaned is the default: cleanup can
/// be off (in which case the two read identically, since `decisions` is
/// empty and `apply` is the identity), but when it is on the tidied text is
/// what a reader wants to see first.
private enum DraftMode: String, CaseIterable, Identifiable {
  case raw, cleaned
  var id: String { rawValue }
  var title: String {
    switch self {
    case .raw: return "Raw"
    case .cleaned: return "Cleaned"
    }
  }
}

/// The window's content.
///
/// Every object here is owned by `AppState` for the life of the process, so
/// they are `@ObservedObject`, never `@StateObject`: `@StateObject` claims
/// ownership and initialises once from an autoclosure, which is the usual
/// reason a view stops updating after its window is rebuilt.
struct LiveMeetingView: View {
  @ObservedObject var recorder: Recorder
  @ObservedObject var live: LiveTranscriptStore
  @ObservedObject var draft: LiveDraft
  @ObservedObject var notes: LiveSummarizer
  @ObservedObject var cards: LiveCardExtractor
  @ObservedObject var cleaner: LiveCleaner
  /// Turns on notes or highlights from an empty tab. A plain closure, so this
  /// view observes nothing new.
  let onSetLiveNoteMode: (LiveNoteMode) -> Void

  @State private var tab: ReaderTab = .draft
  @State private var draftMode: DraftMode = .cleaned
  /// Whether the draft scrolls itself to the newest text. In a window big
  /// enough to read, the user scrolls back to re-check something, and being
  /// pulled to the bottom every five seconds makes that impossible. SwiftUI on
  /// macOS gives no reliable "the user scrolled" signal, so this is explicit
  /// rather than detected.
  @State private var follow = true
  /// `isActive` on the tiers is not published, so a click on Turn On must
  /// change this to draw the tab again.
  @State private var liveMode = SummaryPreferences.liveNoteMode()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Picker("", selection: $tab) {
        ForEach(ReaderTab.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(.horizontal, 12)
      .padding(.top, 8)
      toolbar
      Divider()
      switch tab {
      case .draft: draftTab
      case .notes: notesTab
      case .cards: cardsTab
      case .speakers:
        emptyState("Talk time per speaker needs the final transcript. "
                   + "The live transcript only knows You and Others.")
      }
    }
  }

  // MARK: - Toolbar

  /// In the same position as the toolbar of a saved meeting. The meeting
  /// header holds the state, the clock, Pause and Stop.
  private var toolbar: some View {
    HStack(spacing: 8) {
      if tab == .draft {
        // Only when there is something to compare: with no cleanup the two
        // options show the same text.
        if !cleaner.decisions.isEmpty {
          Picker("", selection: $draftMode) {
            ForEach(DraftMode.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .controlSize(.small)
          .fixedSize()
        }
        Toggle(isOn: $follow) {
          Image(systemName: "arrow.down.to.line")
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .help("Follow the newest text")
        .accessibilityLabel("Follow the newest text")
      }
      Spacer()
      if let copyTitle {
        CopyFeedbackButton(title: copyTitle, help: copyHelp, action: copy)
      }
    }
    .frame(minHeight: 22)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  private var copyTitle: String? {
    switch tab {
    case .draft: return "Copy Transcript"
    case .notes: return "Copy Notes"
    case .cards: return "Copy Highlights"
    case .speakers: return nil
    }
  }

  private var copyHelp: String {
    switch tab {
    case .draft: return "Copy the draft"
    case .notes: return "Copy the notes"
    case .cards: return "Copy the highlights"
    case .speakers: return "Nothing to copy"
    }
  }

  // MARK: - Draft

  /// The raw draft, or the cleaned overlay on top of it, per `draftMode`.
  /// When cleanup never ran `cleaner.decisions` is empty and `apply` is the
  /// identity, so `.cleaned` reads exactly like `.raw`.
  private var displayedDraft: LiveTranscript {
    draftMode == .cleaned ? cleaner.apply(to: draft.transcript) : draft.transcript
  }

  @ViewBuilder
  private var draftTab: some View {
    // Presence, not `live.isActive`: the tier goes inactive the instant the
    // recording stops, and the draft is at its most complete right then.
    if draft.transcript.segments.isEmpty {
      emptyState(draftEmptyMessage)
    } else {
      VStack(alignment: .leading, spacing: 0) {
        if let banner = draftBanner {
          Text(banner)
            .font(.caption)
            .foregroundColor(.orange)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        ScrollViewReader { proxy in
          let segments = displayedDraft.segments
          let runStarts = SpeakerDisplay.runStarts(segments.map { $0.speaker == .you ? "You" : "Others" })
          // A ScrollView and not a List: scroll geometry is dependable here.
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
              ForEach(Array(segments.enumerated()), id: \.offset) { index, seg in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                  Text(runStarts[index] ? (seg.speaker == .you ? "You" : "Others") : "")
                    .font(.callout.weight(.semibold))
                    .foregroundColor(seg.speaker == .you ? .accentColor : .secondary)
                    .frame(width: 56, alignment: .leading)
                  Text(Timestamp.string(from: seg.startSeconds))
                    .font(.callout.monospacedDigit())
                    .foregroundColor(.secondary)
                  Text(seg.text)
                    .foregroundColor(seg.isConfirmed ? .primary : .secondary)
                    .italic(!seg.isConfirmed)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, runStarts[index] ? 6 : 0)
                .id(index)
              }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
          }
          .modifier(FollowTracker(follow: $follow))
          // An overlay, so it can never change the height of the window.
          .overlay(alignment: .bottom) {
            if !follow {
              Button {
                follow = true
              } label: {
                Label("Jump to Newest", systemImage: "arrow.down")
                  .font(.caption)
                  .padding(.horizontal, 10)
                  .padding(.vertical, 5)
                  .background(.regularMaterial, in: Capsule())
              }
              .buttonStyle(.plain)
              .padding(10)
            }
          }
          .onAppear { scrollToNewest(proxy) }
          .onChange(of: follow) { scrollToNewest(proxy) }
          // On the whole transcript, not the segment count: the engine also
          // rewrites the last segment in place when it settles, which changes
          // the text without changing the count. Keyed on the raw draft, not
          // `displayedDraft`: a cleanup update alone must not yank the reader
          // back to the bottom.
          .onChange(of: draft.transcript) { scrollToNewest(proxy) }
        }
      }
    }
  }

  private func scrollToNewest(_ proxy: ScrollViewProxy) {
    guard follow, !draft.transcript.segments.isEmpty else { return }
    proxy.scrollTo(draft.transcript.segments.count - 1, anchor: .bottom)
  }

  private var draftEmptyMessage: String {
    switch live.status {
    case .loadingModel(let fraction):
      return "Loading the speech model — \(Int(fraction * 100)) %"
    case .failed(let reason):
      return "The live draft stopped: \(reason)\nThe recording is not affected."
    case .running, .degraded:
      return "Listening. The first text arrives about six seconds in."
    case .off:
      return recorder.isRecording
        ? "Live transcript is off for this recording. Turn it on in Settings › Recording. It starts with the next recording."
        : "Nothing here yet."
    }
  }

  /// Shown above text that already exists. The draft is never cleared on a
  /// failure: losing it would be worse than showing something stale.
  private var draftBanner: String? {
    switch live.status {
    case .degraded: return "Falling behind."
    case .failed(let reason): return "Stopped: \(reason)"
    case .running, .off, .loadingModel: return nil
    }
  }

  // MARK: - Notes

  @ViewBuilder
  private var notesTab: some View {
    if !notes.blocks.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        if let message = notes.lastErrorMessage {
          Text("The last update failed: \(message)")
            .font(.caption)
            .foregroundColor(.orange)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        // `NotesView` brings its own ScrollView, padding and text selection,
        // so it is used bare here. The panel wraps it in a second ScrollView;
        // do not copy that.
        NotesView(blocks: notes.blocks, onSeek: nil)
      }
    } else if notes.isThinking {
      VStack(spacing: 8) {
        ProgressView()
        Text("Writing the first notes…").foregroundColor(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if notes.isActive {
      emptyState("Waiting for enough to summarize…")
    } else if let message = notes.lastErrorMessage {
      emptyState("The notes failed: \(message)")
    } else {
      tierOffState("Notes during the recording are off.", mode: .notes, name: "Notes")
    }
  }

  // MARK: - Cards

  // Presence, not `cards.isActive`, like the notes tab: the tier goes
  // inactive the instant the recording stops, and the deck stays exactly as
  // complete as it will get right then.
  @ViewBuilder
  private var cardsTab: some View {
    if cards.hasContent {
      VStack(alignment: .leading, spacing: 0) {
        if let message = cards.lastErrorMessage {
          Text("The last update failed: \(message)")
            .font(.caption)
            .foregroundColor(.orange)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        List(cards.visible) { card in
          CardRow(card: card)
        }
        .listStyle(.plain)
      }
    } else if cards.isThinking {
      VStack(spacing: 8) {
        ProgressView()
        Text("Finding the first highlights…").foregroundColor(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if cards.isActive {
      emptyState("Listening for decisions, action items, risks, blockers and questions…")
    } else if let message = cards.lastErrorMessage {
      emptyState("The highlights failed: \(message)")
    } else {
      tierOffState(
        "Highlights are decisions, action items, risks, blockers and questions. They are off.",
        mode: .cards, name: "Highlights")
    }
  }

  // MARK: - Shared

  /// A tier that is off, with the button that turns it on here. Both tiers
  /// read the live transcript, so without it the tab says that instead.
  @ViewBuilder
  private func tierOffState(_ message: String, mode: LiveNoteMode, name: String) -> some View {
    if live.isActive {
      VStack(spacing: 10) {
        Text(message)
          .multilineTextAlignment(.center)
          .foregroundColor(.secondary)
        Button(liveMode == .off || liveMode == mode ? "Turn On \(name)" : "Switch to \(name)") {
          onSetLiveNoteMode(mode)
          liveMode = mode
        }
        .help("Only one of Notes and Highlights runs during a recording. This applies at once.")
      }
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      emptyState(message + " They need the live transcript, which starts with a recording.")
    }
  }

  private func emptyState(_ message: String) -> some View {
    Text(message)
      .multilineTextAlignment(.center)
      .foregroundColor(.secondary)
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// Returns false when there was nothing to copy, so no "Copied" appears.
  private func copy() -> Bool {
    // `fileText()` is the same renderer that writes `meeting_x.live.txt`, so
    // the clipboard matches the file and round-trips through `TranscriptParser`.
    // `notes.summary` is not `@Published`, but it is assigned together with
    // `blocks` in one main-actor block, so a body that renders `blocks` always
    // reads a matching summary.
    let text: String
    switch tab {
    case .draft: text = displayedDraft.fileText()
    case .notes: text = notes.summary
    case .cards: text = cardsText()
    case .speakers: text = ""
    }
    guard !text.isEmpty else { return false }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    return true
  }

  /// One line per visible card: `KIND  HH:MM:SS  text`, with an owner/due
  /// suffix when either is present.
  private func cardsText() -> String {
    cards.visible.map { card in
      var line = "\(card.kind.title.uppercased())  \(Timestamp.string(from: card.startSeconds ?? 0))  \(card.text)"
      let caption = [card.owner, card.due].compactMap { $0 }.joined(separator: " · ")
      if !caption.isEmpty { line += " — \(caption)" }
      return line
    }.joined(separator: "\n")
  }
}

/// Follows the reader's scrolling where the system can report it (macOS 15 and
/// later). On macOS 14 the Follow toggle is the control.
private struct FollowTracker: ViewModifier {
  @Binding var follow: Bool

  func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.onScrollGeometryChange(for: ScrollSample.self) { geometry in
        ScrollSample(
          offset: geometry.visibleRect.minY,
          contentHeight: geometry.contentSize.height,
          viewportHeight: geometry.visibleRect.height)
      } action: { old, new in
        follow = ScrollFollowRule.next(follow: follow, previous: old, current: new)
      }
    } else {
      content
    }
  }
}

/// The elapsed clock, alone in its own view so that `RecordingMeters`
/// publishing ten times a second cannot invalidate the transcript list.
struct LiveClock: View {
  @ObservedObject var meters: RecordingMeters

  var body: some View {
    Text(meters.elapsedString)
      .font(.system(.callout, design: .monospaced))
      .foregroundColor(.secondary)
  }
}
