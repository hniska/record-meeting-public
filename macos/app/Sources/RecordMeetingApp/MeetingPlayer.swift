import AppKit
import AVFoundation
import RecordMeetingCore
import SwiftUI

/// The one audio player of a meeting. Transcript lines, notes, highlights, the
/// header button and the bar all use it, so audio that plays can always be
/// stopped from the bar.
///
/// `isPlaying` and `startedFrom` change only on a user action. The position
/// changes four times a second while audio plays, so it has its own object:
/// only the scrubber observes it, and a transcript list that shows this player
/// is not built again for each tick. This is the same split as
/// `RecordingMeters`.
@MainActor
final class MeetingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @MainActor
  final class Clock: ObservableObject {
    @Published fileprivate(set) var position: TimeInterval = 0
  }

  let clock = Clock()

  @Published private var state = PlaybackState()
  @Published private(set) var isReady = false
  @Published private(set) var loadFailed = false

  var isPlaying: Bool { state.isPlaying }
  var startedFrom: TimeInterval? { state.startedFrom }
  var duration: TimeInterval { state.duration }

  private var audio: AVAudioPlayer?
  private var source: URL?
  private var timer: Timer?
  /// A command given while the file was opening.
  private var pending: PlaybackCommand?

  /// `AVAudioPlayer` is not `Sendable`. The box only carries it from the
  /// background task that opened it to the main actor, and the task keeps no
  /// reference.
  private struct OpenedAudio: @unchecked Sendable {
    let player: AVAudioPlayer
  }

  /// Opens the file off the main thread, because a long recording takes time
  /// to open. A second call with the same file does nothing.
  func load(_ url: URL) {
    guard url != source else { return }
    stop()
    source = url
    audio = nil
    isReady = false
    loadFailed = false
    state.duration = 0
    Task { [weak self] in
      let opened = await Task.detached(priority: .userInitiated) { () -> OpenedAudio? in
        guard let player = try? AVAudioPlayer(contentsOf: url), player.prepareToPlay() else {
          return nil
        }
        return OpenedAudio(player: player)
      }.value
      self?.didOpen(opened?.player, for: url)
    }
  }

  private func didOpen(_ opened: AVAudioPlayer?, for url: URL) {
    // A later `load` replaced this file while it was opening.
    guard url == source else { return }
    guard let opened else {
      Log.error(.app, "Could not open \(url.lastPathComponent) for playback")
      loadFailed = true
      state.finished()
      pending = nil
      return
    }
    opened.delegate = self
    audio = opened
    state.duration = opened.duration
    isReady = true
    if let command = pending {
      pending = nil
      apply(command)
    }
  }

  // MARK: - Actions

  /// The play button or the Space key.
  func togglePlay() {
    guard isReady else { return }
    apply(state.togglePlay())
  }

  /// A click on a transcript line.
  func toggleLine(at seconds: TimeInterval) {
    apply(state.toggleLine(at: seconds))
  }

  /// A timestamp in the notes or a highlight.
  func seek(to seconds: TimeInterval) {
    apply(state.seek(to: seconds))
  }

  /// The scrubber. Audio that plays continues from the new position.
  func scrub(to seconds: TimeInterval) {
    guard let audio else { return }
    state.scrubbed()
    audio.currentTime = PlaybackState.clamp(seconds, duration: state.duration)
    clock.position = audio.currentTime
  }

  func stop() {
    audio?.stop()
    pending = nil
    state.stop()
    stopTimer()
  }

  private func apply(_ command: PlaybackCommand) {
    guard let audio else {
      pending = command
      return
    }
    switch command {
    case .play(let from):
      audio.currentTime = PlaybackState.clamp(from, duration: state.duration)
      start(audio)
    case .resume:
      start(audio)
    case .pause:
      audio.pause()
      stopTimer()
    }
    clock.position = audio.currentTime
  }

  private func start(_ audio: AVAudioPlayer) {
    guard audio.play() else {
      state.finished()
      stopTimer()
      return
    }
    startTimer()
  }

  // MARK: - Position

  private func startTimer() {
    guard timer == nil else { return }
    let tick = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else {
          timer.invalidate()
          return
        }
        if let audio = self.audio { self.clock.position = audio.currentTime }
      }
    }
    // `.common`, so the position also moves while the user drags or scrolls.
    RunLoop.main.add(tick, forMode: .common)
    timer = tick
  }

  private func stopTimer() {
    timer?.invalidate()
    timer = nil
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor [weak self] in
      guard let self, self.audio === player else { return }
      self.state.finished()
      self.stopTimer()
      self.clock.position = player.currentTime
    }
  }
}

/// Play/pause, position and length. Fixed height and single-line text, because
/// a row in the meeting detail that can grow pushes the minimum size of the
/// split view.
struct MeetingPlayerBar: View {
  @ObservedObject var player: MeetingPlayer

  var body: some View {
    HStack(spacing: 10) {
      Button {
        player.togglePlay()
      } label: {
        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
          .frame(width: 22, height: 22)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .disabled(!player.isReady)
      .help("Play or pause the recording (Space)")
      .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

      if player.loadFailed {
        Text("This recording cannot be played.")
          .font(.caption)
          .foregroundColor(.secondary)
          .lineLimit(1)
        Spacer(minLength: 0)
      } else {
        PlayerScrubber(player: player, clock: player.clock)
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 40)
    .background(SpaceKeyMonitor { player.togglePlay() })
  }
}

/// The only view that observes the position.
private struct PlayerScrubber: View {
  @ObservedObject var player: MeetingPlayer
  @ObservedObject var clock: MeetingPlayer.Clock
  /// Set while the user drags, so the timer does not pull the knob back.
  @State private var dragPosition: Double?

  private var shownPosition: Double { dragPosition ?? clock.position }

  var body: some View {
    HStack(spacing: 8) {
      Text(ElapsedFormat.string(from: shownPosition))
        .font(.caption.monospacedDigit())
        .foregroundColor(.secondary)
        .lineLimit(1)
      Slider(
        value: Binding(get: { shownPosition }, set: { dragPosition = $0 }),
        in: 0...max(player.duration, 1)
      ) { isEditing in
        if !isEditing, let position = dragPosition {
          player.scrub(to: position)
          dragPosition = nil
        }
      }
      .controlSize(.small)
      .labelsHidden()
      .disabled(!player.isReady)
      .accessibilityLabel("Playback position")
      .accessibilityValue(ElapsedFormat.string(from: shownPosition))
      Text(ElapsedFormat.string(from: player.duration))
        .font(.caption.monospacedDigit())
        .foregroundColor(.secondary)
        .lineLimit(1)
    }
  }
}

/// A small mark on the transcript line that started the audio. It observes the
/// player itself, so the list above it does not have to.
struct PlayingLineMark: View {
  @ObservedObject var player: MeetingPlayer
  let seconds: TimeInterval?

  var body: some View {
    if player.isPlaying, let seconds, player.startedFrom == seconds {
      Image(systemName: "speaker.wave.2.fill")
        .foregroundColor(.accentColor)
        .font(.caption)
        .accessibilityLabel("Playing")
    }
  }
}

/// Space plays or pauses, in the window that holds this view.
///
/// A local event monitor and not `.keyboardShortcut(.space)`: a SwiftUI
/// shortcut with no modifier also takes the Space key away from a text field.
/// The monitor lets the key through when a text field is being edited or a
/// control has the keyboard focus.
struct SpaceKeyMonitor: NSViewRepresentable {
  let action: () -> Void

  final class Coordinator {
    var action: () -> Void
    var monitor: Any?
    /// True after Tab, until the next click.
    var focusCameFromTab = false

    init(action: @escaping () -> Void) {
      self.action = action
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(action: action)
  }

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    let coordinator = context.coordinator
    coordinator.monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .leftMouseDown]
    ) { [weak view] event in
      if event.type == .leftMouseDown {
        coordinator.focusCameFromTab = false
        return event
      }
      if event.keyCode == 48 {
        coordinator.focusCameFromTab = true
        return event
      }
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard event.keyCode == 49, modifiers.isEmpty, !event.isARepeat,
        let window = view?.window, event.window === window, window.isKeyWindow,
        SpaceKeyRule.playerTakesSpace(
          focus: Self.focus(of: window.firstResponder),
          focusCameFromTab: coordinator.focusCameFromTab)
      else { return event }
      coordinator.action()
      return nil
    }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    context.coordinator.action = action
  }

  static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
    if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    coordinator.monitor = nil
  }

  /// Selectable transcript text is a text view that is not editable, so it
  /// does not count as text entry.
  private static func focus(of responder: NSResponder?) -> SpaceKeyRule.Focus {
    if let text = responder as? NSTextView { return text.isEditable ? .editableText : .other }
    return responder is NSButton || responder is NSSegmentedControl ? .control : .other
  }
}

/// A click target that looks like text until the pointer is on it.
struct HoverHighlightButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Highlight(configuration: configuration)
  }

  private struct Highlight: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovering = false

    var body: some View {
      configuration.label
        .padding(.horizontal, 3)
        .background(
          RoundedRectangle(cornerRadius: 4)
            .fill(Color.secondary.opacity(isHovering ? 0.18 : 0))
        )
        .opacity(configuration.isPressed ? 0.6 : 1)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
  }
}

/// The one Copy control of the meeting views. `action` returns false when there
/// was nothing to copy, and then no "Copied" appears.
struct CopyFeedbackButton: View {
  let title: String
  let help: String
  let action: () -> Bool
  @State private var didCopy = false

  var body: some View {
    Button {
      guard action() else { return }
      withAnimation { didCopy = true }
      Task {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        withAnimation { didCopy = false }
      }
    } label: {
      Label(didCopy ? "Copied" : title, systemImage: didCopy ? "checkmark" : "doc.on.doc")
        .font(.caption)
        .foregroundColor(didCopy ? .green : nil)
    }
    .buttonStyle(.plain)
    .help(help)
  }
}
