import AppKit
import RecordMeetingCore
import SwiftUI

@main
struct RecordMeetingApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var state = AppState()

  var body: some Scene {
    MenuBarExtra {
      MenuView()
        .environmentObject(state)
    } label: {
      MenuBarLabel(state: state, recorder: state.recorder, meters: state.recorder.meters)
    }
    .menuBarExtraStyle(.menu)
  }
}

/// Shows the welcome window on the first launch, and whenever the user opens
/// the app again while it runs. Someone who cannot find the menu bar icon
/// usually double-clicks the app again; without this, nothing would happen.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    WelcomeWindow.showIfFirstLaunch()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    WelcomeWindow.show()
    return false
  }
}

/// The label rendered in the menu bar slot. Pulls `recorder` and `meters` in as
/// separate `@ObservedObject`s so the elapsed-time text actually ticks:
/// `MenuBarExtra`'s label closure does not automatically observe nested
/// ObservableObject fields on `state`.
private struct MenuBarLabel: View {
  @ObservedObject var state: AppState
  @ObservedObject var recorder: Recorder
  @ObservedObject var meters: RecordingMeters

  var body: some View {
    if recorder.isRecording && state.panelCollapsed {
      HStack(spacing: 4) {
        Image(systemName: "circle.fill")
          .foregroundStyle(recorder.isPaused ? Color.red.opacity(0.4) : Color.red)
          .symbolEffect(.pulse, options: .repeating, isActive: !recorder.isPaused)
        Text(meters.elapsedString)
          .monospacedDigit()
      }
    } else if recorder.isRecording && recorder.isPaused {
      Image(systemName: "pause.circle.fill")
        .symbolRenderingMode(.monochrome)
    } else if recorder.isRecording {
      Image(systemName: "record.circle.fill")
        .symbolRenderingMode(.monochrome)
    } else if recorder.transcriptionStatus != nil {
      Image(systemName: "waveform.circle")
        .symbolRenderingMode(.monochrome)
        .symbolEffect(.pulse, options: .repeating, isActive: true)
    } else {
      Image(systemName: "record.circle")
        .symbolRenderingMode(.monochrome)
    }
  }
}
