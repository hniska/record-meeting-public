import AppKit
import RecordMeetingCore
import SwiftUI

struct MenuView: View {
  @EnvironmentObject var state: AppState

  var body: some View {
    MenuContent(state: state, recorder: state.recorder, live: state.live)
  }
}

/// Everything this view observes must stay quiet while a recording runs.
/// `MenuBarExtra` rebuilds the menu whenever an observed object publishes, and
/// a rebuild closes the menu the user is pointing at. That is why the clock and
/// the level meters live in `recorder.meters` and the draft text in
/// `live.draft`, neither of which is observed here: the elapsed time below is a
/// snapshot taken when the menu opens, and it does not tick while it is open.
private struct MenuContent: View {
  @ObservedObject var state: AppState
  @ObservedObject var recorder: Recorder
  @ObservedObject var live: LiveTranscriptStore
  /// Backed by the same key `TranscriptionPreferences` reads. Only the user
  /// writes it, and doing so closes the menu they are pointing at anyway, so
  /// this publisher cannot close the menu underneath them.
  @AppStorage("transcribeAfterRecording") private var transcribeAfterRecording = true
  /// The key `MeetingLanguage` reads. Same reasoning as above. "auto" when the
  /// user never chose, which is what `MeetingLanguage.current()` reads too.
  @AppStorage("lastTranscriptionLanguage") private var language = MeetingLanguage.auto.rawValue

  private var languageTitle: String {
    (MeetingLanguage(rawValue: language) ?? .auto).title
  }

  var body: some View {
    Group {
      // Recording first: it is what the menu is for. The rest of the menu
      // keeps the same order in every state.
      if recorder.isRecording {
        Text(recorder.isPaused
             ? "Paused · \(recorder.meters.elapsedString)"
             : "Recording · \(recorder.meters.elapsedString)")
        Button(recorder.isPaused ? "Resume Recording" : "Pause Recording") {
          state.togglePause()
        }
        Button("Stop Recording") {
          Task { await state.stopRecording() }
        }
        .keyboardShortcut("r", modifiers: [.control, .option, .command])
        Button("Open Current Meeting") {
          state.openCurrentMeeting()
        }
        if state.panelCollapsed {
          Button("Show Recording Controls") {
            state.expandPanel()
          }
        }
      } else {
        Button("Start Recording") {
          Task { await state.startRecording() }
        }
        .keyboardShortcut("r", modifiers: [.control, .option, .command])
        Menu("Recording Options") {
          Menu("Language: \(languageTitle)") {
            Picker("Language", selection: $language) {
              ForEach(MeetingLanguage.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
          }
          Toggle("Live Transcript", isOn: Binding(
            get: { live.isEnabled },
            set: { live.setEnabled($0) }
          ))
          Toggle("Transcribe After Recording", isOn: $transcribeAfterRecording)
          Divider()
          Text("Changes apply to the next recording.")
        }
      }

      backgroundWork

      Divider()

      Button("Open Recordings…") {
        state.openMeeting()
      }
      Menu("Recent Meetings") {
        RecentMeetingsMenu()
      }
      Button("Import Audio…") {
        if let url = AudioFilePicker.pick() {
          Task { await state.transcribeFile(url) }
        }
      }
      .disabled(!state.canTranscribeFile)

      Divider()

      Button("Settings…") {
        SettingsWindow.open(keychain: state.keychain, live: state.live)
      }
      .keyboardShortcut(",", modifiers: .command)
      Menu("Help") {
        Button("Where Is RecordMeeting?") {
          WelcomeWindow.show()
        }
        Divider()
        Button("Open Recordings Folder") {
          NSWorkspace.shared.activateFileViewerSelecting([Constants.recordingsDirectory])
        }
        Button("Open Log") {
          NSWorkspace.shared.open(Log.fileURL)
        }
        Button("Show Log in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL])
        }
        Divider()
        // A constant for the life of the process, so the menu observes
        // nothing new.
        Text(AppVersion.installed)
      }
      Button("Quit RecordMeeting") {
        NSApplication.shared.terminate(nil)
      }
      .keyboardShortcut("q", modifiers: .command)
    }
  }

  /// Work that runs after a recording, named by its meeting. Cancel and Retry
  /// live beside the task in the meeting window, not here.
  @ViewBuilder
  private var backgroundWork: some View {
    if state.transcribingURL == nil, let url = state.readyMeeting,
      let source = HandoffSource.best(for: url), !source.isDraft
    {
      Divider()
      Text("Transcript ready · \(Meeting.discover(url).title())")
      Menu("Continue in") {
        // The menu closes on click, so the result is shown as a notification.
        ContinueInItems(transcriptURL: source.url) { Notifier.shared.handoffPrepared($0) }
      }
      Button("Open Meeting") { state.openMeeting(url) }
      Button("Dismiss") { state.dismissReadyMeeting() }
    }
    if let url = state.transcribingURL {
      Divider()
      Text("Transcribing · \(Meeting.discover(url).title())")
      Button("Open Meeting") { state.openMeeting(url) }
    } else if let url = state.summarizingURL {
      Divider()
      Text("Writing notes · \(Meeting.discover(url).title())")
      Button("Open Meeting") { state.openMeeting(url) }
    }
    if let error = state.lastError {
      Divider()
      Text(error)
      if let url = state.lastErrorMeeting {
        Button("Open Meeting") {
          state.lastError = nil
          state.openMeeting(url)
        }
      }
      Button("Dismiss") {
        state.lastError = nil
      }
    }
  }
}

/// At most five meetings; each opens with one click. Play, transcribe and
/// delete live in the meeting window.
private struct RecentMeetingsMenu: View {
  @EnvironmentObject var state: AppState

  var body: some View {
    // Read here, not into `@State` from `.onAppear`. `onAppear` fires once,
    // when the menu is first built, so the list froze at whatever was on disk
    // then and no later recording ever showed up.
    //
    // Reading it in the body is only half of it: the body runs when `state`
    // publishes, so anything that changes the folder must publish too. That is
    // what `recordingsRevision` is for, and touching it here is what ties this
    // view to it.
    _ = state.recordingsRevision
    let meetings = MeetingLibrary.list(in: Constants.recordingsDirectory, max: 5)
    return Group {
      if meetings.isEmpty {
        Text("No recordings yet")
      } else {
        ForEach(meetings) { meeting in
          Button(meeting.title()) {
            state.openMeeting(meeting.audioURL)
          }
        }
      }
    }
  }
}
