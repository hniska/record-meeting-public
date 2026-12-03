import AppKit
import RecordMeetingCore
import ServiceManagement
import SwiftUI

/// The Settings sections, grouped by purpose rather than by feature.
enum SettingsSection: String, CaseIterable, Identifiable {
  case general, recording, transcription, notes, advanced
  var id: String { rawValue }
  var title: String {
    switch self {
    case .general: return "General"
    case .recording: return "Recording"
    case .transcription: return "Transcription"
    case .notes: return "Notes & Highlights"
    case .advanced: return "Advanced"
    }
  }
  var symbol: String {
    switch self {
    case .general: return "gearshape"
    case .recording: return "record.circle"
    case .transcription: return "text.quote"
    case .notes: return "sparkles"
    case .advanced: return "wrench.and.screwdriver"
    }
  }
}

/// Which section Settings shows. An object, so `SettingsWindow.open(section:)`
/// can move a window that is already open.
@MainActor
final class SettingsNavigation: ObservableObject {
  @Published var section: SettingsSection? = .general
}

struct SettingsView: View {
  let keychain: Keychain
  @ObservedObject var live: LiveTranscriptStore
  @ObservedObject var navigation: SettingsNavigation
  @State private var apiKey: String = ""
  @State private var saved: Bool = false
  @State private var keySaveFailed = false
  @State private var launchAtLogin: Bool = false
  @State private var loginItemError: String?
  /// Guards against the programmatic revert (on failure) re-triggering
  /// register()/unregister() via onChange.
  @State private var isApplyingLoginItemChange = false
  @State private var promptTemplate: String = ""
  @State private var promptSaved: Bool = false
  /// Which prompt the single editor is showing.
  @State private var selectedPrompt: PromptKind = .copyForAI
  /// Unsaved editor text per prompt, so switching the picker does not throw
  /// an edit away. All state lives in this one view, so switching sections
  /// keeps an unsaved edit too.
  @State private var promptDrafts: [PromptKind: String] = [:]

  @State private var liveCleanupEnabled: Bool = false
  /// Re-read, never cached — see `CleanupRefinerFactory.availability`. `nil`
  /// language: this caption is shown before any recording has chosen one.
  @State private var cleanupAvailability: CleanupAvailability = .needsNewerOS

  @State private var claudeStatus: String = "Checking…"
  @State private var claudeLoggedIn: Bool = false
  @State private var autoSummarize: Bool = false
  @State private var liveNoteMode: LiveNoteMode = .off
  @State private var rollingInterval: Double = SummaryPreferences.defaultRollingInterval
  @State private var claudeModel: String = SummaryPreferences.defaultModel
  @State private var claudePath: String = ""

  /// The keys `MeetingLanguage` and `TranscriptionPreferences` read. Saved
  /// at once, like every ordinary preference here.
  @AppStorage("lastTranscriptionLanguage") private var language = MeetingLanguage.auto.rawValue
  @AppStorage("transcribeAfterRecording") private var transcribeAfterRecording = true

  var body: some View {
    HStack(spacing: 0) {
      List(SettingsSection.allCases, selection: $navigation.section) { section in
        Label(section.title, systemImage: section.symbol).tag(section)
      }
      .listStyle(.sidebar)
      .frame(width: 190)
      Divider()
      VStack(spacing: 0) {
        if let recorder = AppState.shared?.recorder {
          RecordingInProgressBanner(recorder: recorder)
        }
        // Grouped, so labels sit inside their rows and the form scrolls itself.
        // The column style put the label column outside a fixed-width frame.
        Form {
          switch navigation.section ?? .general {
          case .general: generalSection
          case .recording: recordingSection
          case .transcription: transcriptionSection
          case .notes: notesSection
          case .advanced: advancedSection
          }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // The empty tabs of a live meeting can change this value too.
    .onReceive(
      NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
        .receive(on: RunLoop.main)
    ) { _ in
      let stored = SummaryPreferences.liveNoteMode()
      if stored != liveNoteMode { liveNoteMode = stored }
    }
    .onAppear {
      apiKey = keychain.get(account: Constants.keychainAccountAssemblyAI) ?? ""
      saved = false
      launchAtLogin = SMAppService.mainApp.status == .enabled
      promptTemplate = PromptPreferences.template(for: selectedPrompt)
      promptSaved = false
      liveCleanupEnabled = LiveCleanupPreferences.isEnabled()
      cleanupAvailability = CleanupRefinerFactory.availability(language: nil)
      autoSummarize = SummaryPreferences.autoSummarize()
      liveNoteMode = SummaryPreferences.liveNoteMode()
      rollingInterval = SummaryPreferences.rollingInterval()
      claudeModel = SummaryPreferences.model()
      claudePath = SummaryPreferences.cliPath() ?? ""
      Task { await refreshClaudeStatus() }
    }
    .onChange(of: apiKey) {
      saved = false
      keySaveFailed = false
    }
    .onChange(of: promptTemplate) { promptSaved = false }
    .onChange(of: selectedPrompt) { old, new in
      // Park the outgoing editor text so an unsaved edit survives the switch.
      promptDrafts[old] = promptTemplate
      promptTemplate = promptDrafts[new] ?? PromptPreferences.template(for: new)
      promptSaved = false
    }
  }

  // MARK: - General

  @ViewBuilder
  private var generalSection: some View {
    Section {
      Toggle("Launch at login", isOn: $launchAtLogin)
        .onChange(of: launchAtLogin) { _, newValue in
          guard !isApplyingLoginItemChange else { return }
          do {
            if newValue {
              try SMAppService.mainApp.register()
            } else {
              try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
          } catch {
            loginItemError = error.localizedDescription
            isApplyingLoginItemChange = true
            launchAtLogin = !newValue
            isApplyingLoginItemChange = false
          }
        }
      if let loginItemError {
        Text(loginItemError).foregroundColor(.red).font(.caption)
      }
    }
    Section {
      LabeledContent("Recordings folder") {
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([Constants.recordingsDirectory])
        }
      }
      Text("~/\(Constants.recordingsDirName). Every meeting keeps its audio, transcripts and notes here.")
        .font(.caption)
        .foregroundColor(.secondary)
      LabeledContent("Start or stop recording", value: "⌃⌥⌘R")
      Text("Works from any app. It uses the default language, with no dialog.")
        .font(.caption)
        .foregroundColor(.secondary)
    }
    Section {
      LabeledContent("RecordMeeting") {
        Text(AppVersion.installed)
          .textSelection(.enabled)
      }
    }
  }

  // MARK: - Recording

  @ViewBuilder
  private var recordingSection: some View {
    Section {
      Picker("Default language", selection: $language) {
        ForEach(MeetingLanguage.allCases) { Text($0.title).tag($0.rawValue) }
      }
      Text("Used by the live transcript and the final transcript.")
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    Section {
      Toggle(
        "Live transcript while recording",
        isOn: Binding(get: { live.isEnabled }, set: { live.setEnabled($0) }))
      Text(
        "Runs on this Mac, with no network and no cost. Text appears about "
        + "six seconds behind and is rough. It is saved beside the audio as "
        + "a .live.txt draft, and it never replaces the final transcript."
      )
      .font(.caption)
      .foregroundColor(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      modelRow
      if let setupError = live.setupError {
        Text(setupError).foregroundColor(.red).font(.caption)
      }
    } header: {
      Text("Live transcript")
    }
    Section {
      Toggle("Clean up the live transcript", isOn: $liveCleanupEnabled)
        .disabled(!live.isEnabled || cleanupAvailability != .ready)
        .onChange(of: liveCleanupEnabled) { _, value in
          LiveCleanupPreferences.setEnabled(value)
          // Also applies to a recording in progress, not just the next one.
          AppState.shared?.liveCleanupChanged()
        }
      Text(live.isEnabled
           ? (cleanupAvailability == .ready
              ? "Adds punctuation and removes filler words with Apple's on-device model."
              : cleanupAvailability.explanation)
           : "Needs the live transcript above.")
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - Transcription

  @ViewBuilder
  private var transcriptionSection: some View {
    Section {
      Toggle("Transcribe after recording", isOn: $transcribeAfterRecording)
      Text("Makes the final transcript, with speakers, when a recording stops.")
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    Section {
      SecureField("API key", text: $apiKey)
        .textFieldStyle(.roundedBorder)
      HStack {
        Button("Save") {
          // "Saved" only once the Keychain says it stored the key.
          let ok = keychain.set(
            account: Constants.keychainAccountAssemblyAI, value: APIKeyInput.cleaned(apiKey))
          saved = ok
          keySaveFailed = !ok
        }
        .disabled(APIKeyInput.cleaned(apiKey).isEmpty)
        .keyboardShortcut(.defaultAction)
        if saved {
          Text("Saved in the Keychain").foregroundColor(.secondary)
        } else if keySaveFailed {
          Text("Could not save the key in the Keychain.").foregroundColor(.red)
        }
      }
      PrivacyNote("The audio file is sent to AssemblyAI to make the final transcript. "
                  + "The live transcript stays on this Mac.")
    } header: {
      Text("AssemblyAI")
    }
  }

  // MARK: - Notes & Highlights

  @ViewBuilder
  private var notesSection: some View {
    Section {
      HStack(spacing: 8) {
        Image(systemName: claudeLoggedIn ? "checkmark.circle.fill" : "exclamationmark.circle")
          .foregroundColor(claudeLoggedIn ? .green : .orange)
          .accessibilityHidden(true)
        Text(claudeStatus).font(.caption).foregroundColor(.secondary)
        Spacer()
        if !claudeLoggedIn {
          Button("Connect Claude…") { signInToClaude() }
        }
        Button("Check Again") { Task { await refreshClaudeStatus() } }
      }
      PrivacyNote("Transcript text is sent to Claude through the Claude Code CLI on this Mac, "
                  + "with your own subscription.")
    } header: {
      Text("Claude Code")
    }
    Section {
      Toggle("Write notes after transcription", isOn: $autoSummarize)
        .onChange(of: autoSummarize) { _, value in
          SummaryPreferences.setAutoSummarize(value)
        }
      Text("Saves the notes beside the recording as a .notes.md file. "
           + "Off until you switch it on, because it uses your Claude subscription.")
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    Section {
      Picker("While recording", selection: $liveNoteMode) {
        ForEach(LiveNoteMode.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .disabled(!live.isEnabled)
      .onChange(of: liveNoteMode) { _, value in
        SummaryPreferences.setLiveNoteMode(value)
        // Also applies to a recording in progress, not just the next one.
        AppState.shared?.liveNoteModeChanged()
      }
      Text(liveNoteModeCaption)
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if !live.isEnabled {
        Button("Enable Live Transcript") { live.setEnabled(true) }
      }
      if liveNoteMode != .off && live.isEnabled {
        Stepper(
          "Update every \(Int(rollingInterval / 60)) min",
          value: $rollingInterval, in: 60...900, step: 60
        )
        .onChange(of: rollingInterval) { _, value in
          SummaryPreferences.setRollingInterval(value)
        }
      }
    }
  }

  // MARK: - Advanced

  @ViewBuilder
  private var advancedSection: some View {
    Section {
      Picker("Model", selection: $claudeModel) {
        Text("Sonnet").tag("sonnet")
        Text("Opus").tag("opus")
      }
      .onChange(of: claudeModel) { _, value in SummaryPreferences.setModel(value) }
      TextField("CLI path", text: $claudePath, prompt: Text("Auto-detect"))
        .textFieldStyle(.roundedBorder)
        .onSubmit {
          SummaryPreferences.setCLIPath(claudePath)
          Task { await refreshClaudeStatus() }
        }
      Text("Press Return to save the path.")
        .font(.caption)
        .foregroundColor(.secondary)
    } header: {
      Text("Claude Code")
    }

    Section {
      Picker("", selection: $selectedPrompt) {
        ForEach(PromptKind.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      Text(selectedPrompt.explanation)
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Text("Placeholders: " + selectedPrompt.requiredPlaceholders.joined(separator: ", "))
        .font(.caption)
        .foregroundColor(.secondary)

      TextEditor(text: $promptTemplate)
        .font(.system(.body, design: .monospaced))
        .frame(height: 160)
        .overlay(
          RoundedRectangle(cornerRadius: 4)
            .stroke(Color.secondary.opacity(0.3))
        )

      // A warning, never a block: the render fallbacks still produce
      // usable output without a placeholder.
      let missing = PromptPreferences.missingPlaceholders(
        in: promptTemplate, for: selectedPrompt)
      if !missing.isEmpty {
        Text("Missing \(missing.joined(separator: " and ")). It still works: "
             + "the content is added at the end instead.")
          .font(.caption)
          .foregroundColor(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack {
        Button("Save") {
          PromptPreferences.set(promptTemplate, for: selectedPrompt)
          promptDrafts[selectedPrompt] = nil
          promptTemplate = PromptPreferences.template(for: selectedPrompt)
          promptSaved = true
        }
        .keyboardShortcut(.defaultAction)
        Button("Restore Default") {
          PromptPreferences.reset(selectedPrompt)
          promptDrafts[selectedPrompt] = nil
          promptTemplate = PromptPreferences.defaultTemplate(for: selectedPrompt)
          promptSaved = false
        }
        if promptSaved {
          Text("Saved").foregroundColor(.secondary)
        }
      }
    } header: {
      Text("Prompts")
    }

    Section {
      HStack {
        Button("Open Log") { NSWorkspace.shared.open(Log.fileURL) }
        Button("Show Log in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL])
        }
      }
    } header: {
      Text("Diagnostics")
    }
  }
}

extension SettingsView {
  /// Asks the CLI who it is logged in as. A logged-out CLI is a normal
  /// answer, not an error, so this never shows a red banner.
  fileprivate func refreshClaudeStatus() async {
    guard let executable = ClaudeCodeClient.locateExecutable(
      override: SummaryPreferences.cliPath())
    else {
      claudeLoggedIn = false
      claudeStatus = "Claude Code CLI not found. Install it, or set its path under Advanced."
      return
    }
    do {
      let status = try await ClaudeCodeClient(executable: executable).authStatus()
      claudeLoggedIn = status.loggedIn
      if status.loggedIn {
        let who = status.email ?? "your account"
        let plan = status.subscriptionType.map { " (\($0))" } ?? ""
        claudeStatus = "Connected as \(who)\(plan)"
      } else {
        claudeStatus = "Claude Code is installed but not signed in."
      }
    } catch {
      claudeLoggedIn = false
      claudeStatus = "Could not read the login status: \(error.localizedDescription)"
    }
  }

  /// Opens Terminal running `claude auth login`, which opens the browser.
  /// The sign-in is interactive, so it cannot happen inside this window.
  fileprivate func signInToClaude() {
    let path = ClaudeCodeClient.locateExecutable(override: SummaryPreferences.cliPath())?.path
      ?? "claude"
    let script = """
      tell application "Terminal"
        activate
        do script "\(path) auth login"
      end tell
      """
    if let apple = NSAppleScript(source: script) {
      var error: NSDictionary?
      apple.executeAndReturnError(&error)
      if let error {
        Log.error(.summary, "Could not open Terminal to sign in: \(error)")
      }
    }
  }

  /// Caption under the "While recording" picker: what runs, or what it needs.
  fileprivate var liveNoteModeCaption: String {
    guard live.isEnabled else {
      return "Needs the live transcript (Settings › Recording), which is what it reads."
    }
    switch liveNoteMode {
    case .off: return "Nothing runs during the recording."
    case .notes:
      return "Keeps running notes in the meeting window, from the live transcript. "
        + "They are saved beside the recording when it stops."
    case .cards:
      return "Finds decisions, action items, risks, blockers and questions, "
        + "saved beside the recording as .cards.json."
    }
  }

  @ViewBuilder
  fileprivate var modelRow: some View {
    HStack(spacing: 8) {
      Text("Speech model").font(.caption)
      Spacer()
      switch live.status {
      case .loadingModel(let fraction):
        ProgressView(value: fraction).frame(width: 120)
        Text("\(Int(fraction * 100)) %").font(.caption).foregroundColor(.secondary)
      default:
        if LiveTranscriptStore.isModelDownloaded {
          Text("Ready").font(.caption).foregroundColor(.secondary)
        } else {
          Text("Not downloaded (\(LiveTranscriptStore.modelDownloadSizeText))")
            .font(.caption).foregroundColor(.secondary)
          Button("Download Speech Model") { live.startDownload() }
        }
      }
    }
  }

}

/// Where data goes. Not orange: orange means that something is wrong.
private struct PrivacyNote: View {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Label {
      Text(text).fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: "lock").accessibilityHidden(true)
    }
    .font(.caption)
    .foregroundColor(.secondary)
  }
}

/// When a change takes effect matters only during a recording, so that is the
/// only time this text shows. This small view is the only part of Settings
/// that observes the recorder.
private struct RecordingInProgressBanner: View {
  @ObservedObject var recorder: Recorder

  var body: some View {
    if recorder.isRecording {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "record.circle")
          .foregroundColor(.red)
          .accessibilityHidden(true)
        Text("A recording is running. Language, Live transcript and Transcribe after recording "
             + "apply to the next recording. Cleanup and While recording apply now.")
          .font(.caption)
          .lineLimit(3)
        Spacer(minLength: 0)
      }
      .padding(10)
      .background(Color.secondary.opacity(0.1))
    }
  }
}

@MainActor
final class SettingsWindow {
  private static var shared: SettingsWindow?

  private let window: NSWindow
  private let navigation: SettingsNavigation

  static func open(keychain: Keychain, live: LiveTranscriptStore, section: SettingsSection? = nil) {
    if shared == nil {
      shared = SettingsWindow(keychain: keychain, live: live)
    }
    if let section { shared?.navigation.section = section }
    shared?.window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  static func promptForKey(keychain: Keychain) -> Bool {
    let alert = NSAlert()
    alert.messageText = "AssemblyAI API key required"
    alert.informativeText = "Paste your AssemblyAI key. It will be stored in the macOS Keychain."
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Skip")

    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
    field.placeholderString = "ASSEMBLYAI_API_KEY"
    alert.accessoryView = field
    alert.window.initialFirstResponder = field

    NSApp.activate(ignoringOtherApps: true)
    let resp = alert.runModal()
    guard resp == .alertFirstButtonReturn else { return false }
    let entered = APIKeyInput.cleaned(field.stringValue)
    guard !entered.isEmpty else { return false }
    return keychain.set(account: Constants.keychainAccountAssemblyAI, value: entered)
  }

  private init(keychain: Keychain, live: LiveTranscriptStore) {
    let navigation = SettingsNavigation()
    self.navigation = navigation
    let host = NSHostingController(
      rootView: SettingsView(keychain: keychain, live: live, navigation: navigation))
    // Do not let SwiftUI drive the window's constraints. With the default
    // sizing options the hosting view posts min/max size constraints from the
    // form, whose wrapping captions never settle, and AppKit throws "more
    // Update Constraints in Window passes than there are views" the moment
    // the window opens. The form scrolls instead, and the window is sized here.
    host.sizingOptions = []
    let win = NSWindow(contentViewController: host)
    win.title = "RecordMeeting Settings"
    win.styleMask = [.titled, .closable, .resizable]
    win.setContentSize(NSSize(width: 760, height: 620))
    win.contentMinSize = NSSize(width: 640, height: 420)
    win.isReleasedWhenClosed = false
    win.center()
    self.window = win
  }
}
