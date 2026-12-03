import AppKit
import RecordMeetingCore
import SwiftUI

/// A small floating controller that appears while recording: state, elapsed
/// time, the two level meters, capture warnings, Pause/Resume, Stop and Open
/// Meeting. After Stop the same panel shows what happened to that meeting.
/// It only controls and reports. The draft, notes and highlights are read in
/// the meeting window, which can be resized; this panel cannot. Pinned near
/// the top-right of the main screen so it sits roughly under the menu-bar icon.
@MainActor
final class RecordingPanel {
  private static var shared: RecordingPanel?

  /// The window has one size, and the card is at the top of it. The space
  /// under a short card is transparent. The height holds the tallest content:
  /// a two-line capture warning together with a live transcript failure. The
  /// width holds the three button labels at regular size.
  static let size = NSSize(width: 320, height: 190)

  private let panel: NSPanel
  private let host: NSHostingController<AnyView>

  static func show(
    recorder: Recorder,
    live: LiveTranscriptStore,
    language: String,
    onStop: @escaping () -> Void,
    onCollapse: @escaping () -> Void,
    onOpenMeeting: @escaping () -> Void,
    onTogglePause: @escaping () -> Void
  ) {
    present(
      RecordingPanelView(
        recorder: recorder,
        meters: recorder.meters,
        live: live,
        language: language,
        onStop: onStop,
        onCollapse: onCollapse,
        onOpenMeeting: onOpenMeeting,
        onTogglePause: onTogglePause
      ),
      // The controller stays visible in a screen share, as it always was.
      sharingType: .readOnly)
  }

  /// Changes the panel to the status of a stopped meeting, in the same place.
  static func showSaved(
    tracker: SavedMeetingTracker,
    onOpenMeeting: @escaping () -> Void,
    onClose: @escaping () -> Void
  ) {
    present(
      SavedMeetingPanelView(tracker: tracker, onOpenMeeting: onOpenMeeting, onClose: onClose),
      // A status about a finished meeting must not appear in the next share.
      sharingType: .none)
  }

  /// Says that a recording did not start. The start often comes from the
  /// global shortcut, when no menu or window is open to show an error.
  static func showStartFailure(
    _ failure: RecordingStartFailure,
    onTryAgain: @escaping () -> Void,
    onClose: @escaping () -> Void
  ) {
    // A new panel, so a second failure gets its whole time on the screen.
    hide()
    present(
      StartFailurePanelView(failure: failure, onTryAgain: onTryAgain, onClose: onClose),
      sharingType: .none)
  }

  static func hide() {
    shared?.panel.orderOut(nil)
    shared = nil
  }

  private static func present(_ view: some View, sharingType: NSWindow.SharingType) {
    let root = AnyView(
      view.frame(width: size.width, height: size.height, alignment: .top))
    if let existing = shared {
      existing.host.rootView = root
      existing.panel.sharingType = sharingType
      existing.panel.invalidateShadow()
      existing.panel.orderFrontRegardless()
      return
    }
    shared = RecordingPanel(root: root, sharingType: sharingType)
  }

  private init(root: AnyView, sharingType: NSWindow.SharingType) {
    let host = NSHostingController(rootView: root)
    // The window is sized here, not by SwiftUI, like the other windows.
    host.sizingOptions = []
    let panel = NSPanel(contentViewController: host)
    panel.styleMask = [.borderless, .nonactivatingPanel]
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.sharingType = sharingType
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = true

    let size = Self.size
    if panel.setFrameUsingName("RecordingPanel") {
      // A saved frame of another size: keep its top-left corner.
      let top = panel.frame.maxY
      panel.setContentSize(size)
      panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top))
      // A frame saved at a smaller width can now pass the screen edge.
      if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame,
        panel.frame.maxX > visible.maxX
      {
        panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width, y: panel.frame.minY))
      }
    } else {
      panel.setContentSize(size)
      if let screen = NSScreen.main {
        let x = screen.visibleFrame.maxX - size.width - 12
        let y = screen.visibleFrame.maxY - size.height - 12
        panel.setFrameOrigin(NSPoint(x: x, y: y))
      }
    }
    panel.setFrameAutosaveName("RecordingPanel")

    self.host = host
    self.panel = panel
    panel.orderFrontRegardless()
  }
}

/// What the panel says about the meeting that stopped. Separate from `Recorder`
/// and not `@Published` on `AppState`, because the menu must not observe it.
@MainActor
final class SavedMeetingTracker: ObservableObject {
  @Published private(set) var progress: SavedMeetingProgress?

  func begin(meeting: URL) {
    progress = SavedMeetingProgress(meeting: meeting)
  }

  /// Does nothing when the panel is closed, or for another meeting.
  func apply(_ event: SavedMeetingEvent, for url: URL) {
    guard var updated = progress else { return }
    updated.apply(event, for: url)
    if updated != progress { progress = updated }
  }

  func clear() {
    progress = nil
  }
}

struct RecordingPanelView: View {
  @ObservedObject var recorder: Recorder
  /// The clock and the level meters publish many times a second, so they are
  /// their own object. The panel is the one place that wants every update.
  @ObservedObject var meters: RecordingMeters
  @ObservedObject var live: LiveTranscriptStore
  /// The language this recording uses, from the snapshot taken at its start.
  let language: String
  let onStop: () -> Void
  let onCollapse: () -> Void
  let onOpenMeeting: () -> Void
  let onTogglePause: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        // The state is in the text and the symbol shape, not only the color.
        Image(systemName: recorder.isPaused ? "pause.circle.fill" : "record.circle.fill")
          .foregroundStyle(recorder.isPaused ? Color.orange : Color.red)
          .symbolEffect(.pulse, options: .repeating, isActive: !recorder.isPaused)
          .accessibilityHidden(true)
        Text(RecordingPanelTitle.text(isPaused: recorder.isPaused, language: language))
          .font(.system(.callout).weight(.semibold))
          .lineLimit(1)
        Spacer()
        Text(meters.elapsedString)
          .font(.system(.callout, design: .monospaced))
          .foregroundColor(.secondary)
          .accessibilityLabel("Elapsed time \(meters.elapsedString)")
        Button(action: onCollapse) {
          Image(systemName: "minus.circle.fill")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Hide the recording controls. Show them again from the menu bar.")
        .accessibilityLabel("Hide Recording Controls")
      }
      MeterRow(label: "Microphone", level: meters.mic)
      MeterRow(label: "System Audio", level: meters.system)
      if let warning = meters.captureWarning {
        CaptureWarningRow(warning: warning, onRaiseInputVolume: recorder.raiseInputVolume)
      }
      if case .failed = live.status {
        Text("Live transcript stopped. The recording continues.")
          .font(.caption2)
          .foregroundColor(.orange)
      }
      // Stop is at the trailing edge, away from Pause's usual path, because a
      // Stop cannot be undone.
      HStack(spacing: 6) {
        Button(action: onOpenMeeting) {
          Text("Open Meeting")
        }
        .buttonStyle(.bordered)
        // Its full width first, or the equal split cuts the label.
        .fixedSize()
        .help("Read the live transcript, notes and highlights in the meeting window")

        Button(action: onTogglePause) {
          Label(
            recorder.isPaused ? "Resume" : "Pause",
            systemImage: recorder.isPaused ? "play.fill" : "pause.fill"
          )
          // One width for both labels, so Stop does not move at a pause.
          .frame(width: 80)
        }
        .buttonStyle(.bordered)
        .fixedSize()

        Button(action: onStop) {
          Label("Stop", systemImage: "stop.fill")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
      }
      .controlSize(.regular)
    }
    .padding(12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
  }
}

/// A capture problem. A notification can be hidden during a meeting, so the
/// panel shows the problem too. The symbol and the text carry the meaning, so
/// it does not depend on color.
private struct CaptureWarningRow: View {
  let warning: CaptureWarning
  let onRaiseInputVolume: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Image(systemName: symbol)
        .accessibilityHidden(true)
      Text(warning.message)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
      // Inline, because the panel has one fixed height.
      if let url = warning.permissionSettingsURL {
        Spacer(minLength: 0)
        Button("Check Permission") { NSWorkspace.shared.open(url) }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .fixedSize()
          .help("Open the privacy page in System Settings")
      }
      if case .microphoneLow(let canRaise) = warning {
        Spacer(minLength: 0)
        if canRaise {
          Button("Raise to \(Int(InputVolumeAdvice.target * 100)) %", action: onRaiseInputVolume)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help("Set the macOS input volume to \(Int(InputVolumeAdvice.target * 100)) %")
        } else {
          Button("Sound Settings") {
            NSWorkspace.shared.open(CaptureWarning.soundInputSettingsURL)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .fixedSize()
          .help("This microphone has no volume control that the app can set")
        }
      }
    }
    .font(.caption)
    .foregroundColor(warning.isSerious ? .red : .secondary)
  }
}

extension CaptureWarningRow {
  private var symbol: String {
    if warning.isSerious { return "exclamationmark.triangle.fill" }
    if case .microphoneLow = warning { return "mic" }
    return "speaker.slash"
  }
}

/// The panel after Stop: what happened to that one meeting.
struct SavedMeetingPanelView: View {
  @ObservedObject var tracker: SavedMeetingTracker
  let onOpenMeeting: () -> Void
  let onClose: () -> Void

  var body: some View {
    if let progress = tracker.progress {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          symbol(for: progress.phase)
          Text(progress.phase.title)
            .font(.system(.callout).weight(.semibold))
            .lineLimit(1)
          Spacer()
          Button(action: onClose) {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .help("Close. The work continues.")
          .accessibilityLabel("Close")
        }
        // `discover`, so a title the user gave the meeting is shown.
        Text(Meeting.discover(progress.meeting).title())
          .font(.caption)
          .foregroundColor(.secondary)
          .lineLimit(1)
        HStack {
          Spacer()
          if progress.phase == .transcriptReady {
            Button("Open Meeting", action: onOpenMeeting)
              .buttonStyle(.borderedProminent)
          } else {
            Button("Open Meeting", action: onOpenMeeting)
              .buttonStyle(.bordered)
          }
        }
        .controlSize(.regular)
      }
      .padding(12)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      // Runs again for each change, so only a final phase can close the panel.
      .task(id: progress) {
        guard let delay = progress.autoCloseDelay else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        if !Task.isCancelled { onClose() }
      }
    }
  }

  @ViewBuilder
  private func symbol(for phase: SavedMeetingPhase) -> some View {
    switch phase {
    case .saving, .transcribing:
      ProgressView().controlSize(.small)
    case .audioSaved:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
        .accessibilityHidden(true)
    case .transcriptReady:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
        .accessibilityHidden(true)
    case .needsAttention:
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
        .accessibilityHidden(true)
    }
  }
}

/// The panel when a recording did not start. The symbol and the text carry
/// the meaning, so it does not depend on color.
struct StartFailurePanelView: View {
  let failure: RecordingStartFailure
  let onTryAgain: () -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(Color.orange)
          .accessibilityHidden(true)
        Text(failure.headline)
          .font(.system(.callout).weight(.semibold))
          .lineLimit(1)
        Spacer()
        Button(action: onClose) {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Close")
        .accessibilityLabel("Close")
      }
      Text(failure.reason)
        .font(.caption)
        .foregroundColor(.secondary)
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)
        .help(failure.reason)
      HStack {
        Spacer()
        if let page = failure.privacyPage {
          Button("Open System Settings") { NSWorkspace.shared.open(page.url) }
            .buttonStyle(.bordered)
        }
        Button("Try Again", action: onTryAgain)
          .buttonStyle(.borderedProminent)
      }
      .controlSize(.regular)
    }
    .padding(12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .task {
      try? await Task.sleep(nanoseconds: UInt64(failure.autoCloseDelay * 1_000_000_000))
      if !Task.isCancelled { onClose() }
    }
  }
}

private struct MeterRow: View {
  let label: String
  let level: Float

  var body: some View {
    HStack(spacing: 8) {
      Text(label)
        .font(.caption)
        .frame(width: 82, alignment: .leading)
        .foregroundColor(.secondary)
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: 3)
            .fill(Color.secondary.opacity(0.18))
          RoundedRectangle(cornerRadius: 3)
            .fill(color(for: level))
            .frame(width: max(2, geo.size.width * CGFloat(min(1, level))))
        }
      }
      .frame(height: 6)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(label) level")
    .accessibilityValue("\(Int(min(1, level) * 100)) percent")
  }

  private func color(for level: Float) -> Color {
    if level > 0.9 { return .red }
    if level > 0.6 { return .yellow }
    return .green
  }
}
