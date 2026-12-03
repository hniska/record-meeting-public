import AppKit
import RecordMeetingCore
import SwiftUI

/// A chat app found on this Mac. The bundle ID says which build it is, and
/// that decides whether it has a new-chat link.
struct InstalledChatApp {
  let app: ChatApp
  let bundleIdentifier: String
  let url: URL
}

/// "Continue in…": hands a meeting's transcript to Claude or ChatGPT, from
/// the meeting window, the menu or a notification. One implementation, so
/// every surface behaves and reports the same way.
///
/// The transcript goes as a file, never in a link (Claude cuts a link after
/// about 14,400 characters, without a warning). Nothing here runs by itself:
/// every call comes from a click.
@MainActor
enum HandoffService {
  /// The build of `app` on this Mac, or nil. Asked on every call, so an app
  /// installed while RecordMeeting runs is found.
  static func installed(_ app: ChatApp) -> InstalledChatApp? {
    app.bundleIdentifiers.lazy.compactMap { id in
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        .map { InstalledChatApp(app: app, bundleIdentifier: id, url: $0) }
    }.first
  }

  /// The title of a Continue in… item: the app, or its website.
  static func title(for app: ChatApp) -> String {
    installed(app) == nil ? "\(app.displayName) on the Web" : app.displayName
  }

  /// Prepares a new chat and returns what the user must know: what was
  /// prepared, and what they must still check. Never says "sent".
  @discardableResult
  static func continueIn(_ app: ChatApp, transcriptURL: URL) -> String {
    let target = installed(app)
    let template = PromptPreferences.template(for: .copyForAI)
    let prompt = ChatHandoff.prompt(template: template, attachmentName: transcriptURL.lastPathComponent)
    let plan = HandoffPlan.make(
      app: app, installedBundleIdentifier: target?.bundleIdentifier, prompt: prompt)

    switch plan.clipboard {
    case .nothing: break
    case .prompt: copy(prompt)
    case .promptWithTranscript: copy(fullText(transcriptURL: transcriptURL))
    }

    switch plan.route {
    case .webThenClipboard(let url):
      NSWorkspace.shared.open(url)
    case .clipboardThenFile:
      if let target { attach(transcriptURL, to: target, after: 0) }
    case .linkThenFile(let link):
      guard let target else { break }
      // The link must come first: it opens a new conversation, and a file
      // opened before it would land in the conversation that was open. The
      // link goes to this app by path, because another app can claim
      // `codex://` too.
      let wasRunning = !NSRunningApplication
        .runningApplications(withBundleIdentifier: target.bundleIdentifier).isEmpty
      NSWorkspace.shared.open(
        [link], withApplicationAt: target.url, configuration: NSWorkspace.OpenConfiguration()
      ) { running, error in
        if let error {
          Log.error(.app, "Cannot open the new-chat link in \(app.displayName): \(error)")
        }
        Task { @MainActor in
          // A cold start needs longer: the app must finish launching and
          // then switch to the new conversation before the file arrives.
          await waitUntilLaunched(running)
          attach(transcriptURL, to: target, after: wasRunning ? 1.5 : 3.5)
        }
      }
    }
    Log.info(.app, "Continue in \(app.displayName): \(transcriptURL.lastPathComponent)")
    return plan.feedback
  }

  /// "Copy Transcript + Instructions": the prompt with the whole transcript
  /// in it, for any assistant.
  @discardableResult
  static func copyWithInstructions(transcriptURL: URL) -> String {
    copy(fullText(transcriptURL: transcriptURL))
    return "The instructions and the full transcript are on the clipboard. Paste them into any assistant."
  }

  static func showFile(_ transcriptURL: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([transcriptURL])
  }

  // MARK: - Private

  /// Always the whole file, never the lines a search in the viewer shows.
  private static func fullText(transcriptURL: URL) -> String {
    let transcript = (try? String(contentsOf: transcriptURL, encoding: .utf8)) ?? ""
    return PromptTemplate.render(
      template: PromptPreferences.template(for: .copyForAI), transcript: transcript)
  }

  private static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  private static func waitUntilLaunched(_ app: NSRunningApplication?) async {
    guard let app else { return }
    for _ in 0..<40 where !app.isFinishedLaunching {
      try? await Task.sleep(nanoseconds: 250_000_000)
    }
  }

  private static func attach(_ file: URL, to target: InstalledChatApp, after seconds: Double) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
      NSWorkspace.shared.open(
        [file], withApplicationAt: target.url, configuration: NSWorkspace.OpenConfiguration()
      ) { _, error in
        if let error {
          Log.error(.app, "Cannot open \(file.lastPathComponent) in \(target.app.displayName): \(error)")
        }
      }
    }
  }
}

/// The items of a Continue in… menu. Shared by the meeting window and the
/// menu bar menu, so both offer the same choices in the same order.
struct ContinueInItems: View {
  let transcriptURL: URL
  /// Receives what the user must know after the handoff.
  let onResult: (String) -> Void

  var body: some View {
    ForEach(ChatApp.allCases, id: \.self) { app in
      Button(HandoffService.title(for: app)) {
        onResult(HandoffService.continueIn(app, transcriptURL: transcriptURL))
      }
    }
    Divider()
    Button("Copy Transcript + Instructions") {
      onResult(HandoffService.copyWithInstructions(transcriptURL: transcriptURL))
    }
    Button("Show Transcript File") { HandoffService.showFile(transcriptURL) }
    Divider()
    Button("Edit Instructions…") {
      if let state = AppState.shared {
        SettingsWindow.open(keychain: state.keychain, live: state.live, section: .advanced)
      }
    }
  }
}
