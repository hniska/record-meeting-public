import AppKit
import Foundation
import RecordMeetingCore
import UserNotifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
  static let shared = Notifier()

  private let categoryID = "TRANSCRIPT_READY"
  private let notesCategoryID = "NOTES_READY"
  private let revealActionID = "REVEAL"
  private let openActionID = "OPEN"
  private let copyForAIActionID = "COPY_FOR_AI"
  /// `HANDOFF_<ChatApp.rawValue>`: Continue in that app.
  private let handoffActionPrefix = "HANDOFF_"

  override init() {
    super.init()
    let center = UNUserNotificationCenter.current()
    center.delegate = self

    // The next step, right where the user learns the transcript is ready.
    // Only apps on this Mac: the list is fixed when the app starts. The
    // handoff actions do not bring RecordMeeting to the front.
    let open = UNNotificationAction(identifier: openActionID, title: "Open Meeting", options: [.foreground])
    let handoffs = ChatApp.allCases
      .filter { app in
        app.bundleIdentifiers.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
      }
      .map { app in
        UNNotificationAction(
          identifier: handoffActionPrefix + app.rawValue, title: "Open in \(app.displayName)", options: [])
      }
    let copyForAI = UNNotificationAction(
      identifier: copyForAIActionID, title: "Copy Transcript + Instructions", options: [])
    let category = UNNotificationCategory(
      identifier: categoryID,
      actions: [open] + handoffs + [copyForAI],
      intentIdentifiers: [],
      options: []
    )
    // Notes open the same transcript window, which shows them on its Notes
    // tab; Reveal points at the .notes.md file itself.
    let revealNotes = UNNotificationAction(
      identifier: revealActionID, title: "Reveal in Finder", options: [])
    let openNotes = UNNotificationAction(
      identifier: openActionID, title: "Open notes", options: [.foreground])
    let notesCategory = UNNotificationCategory(
      identifier: notesCategoryID,
      actions: [openNotes, revealNotes],
      intentIdentifiers: [],
      options: []
    )
    center.setNotificationCategories([category, notesCategory])
  }

  /// Request authorization once at launch. Safe to call repeatedly.
  func requestAuthorization() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }

  func transcriptionFailed(message: String) {
    let content = UNMutableNotificationContent()
    content.title = "Transcription failed"
    content.body = message
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(request)
  }

  func importFailed(message: String) {
    let content = UNMutableNotificationContent()
    content.title = "Could not import the audio file"
    content.body = message
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  func transcriptReady(transcriptURL: URL) {
    let content = UNMutableNotificationContent()
    content.title = "Transcript ready"
    content.body = MeetingLibrary.displayTitle(forFile: transcriptURL)
    content.userInfo = ["path": transcriptURL.path]
    content.categoryIdentifier = categoryID
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(request)
  }

  func notesReady(notesURL: URL, transcriptURL: URL) {
    let content = UNMutableNotificationContent()
    content.title = "Meeting notes ready"
    content.body = MeetingLibrary.displayTitle(forFile: notesURL)
    // "path" is what Open acts on; "revealPath" is what Reveal acts on.
    content.userInfo = ["path": transcriptURL.path, "revealPath": notesURL.path]
    content.categoryIdentifier = notesCategoryID
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  /// What a Continue in… prepared, when there is no window to show it in
  /// (the menu, or a notification action).
  func handoffPrepared(_ message: String) {
    let content = UNMutableNotificationContent()
    content.title = "Continue in…"
    content.body = message

    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  /// The mic clock drives the file, so a stalled microphone means the
  /// recording is no longer growing. Worth interrupting the user for.
  func microphoneLost(message: String) {
    let content = UNMutableNotificationContent()
    content.title = "Recording stopped capturing"
    content.body = message
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  /// The second signal, after the panel: macOS can hide this one during Focus
  /// and screen sharing.
  func recordingDidNotStart(message: String) {
    let content = UNMutableNotificationContent()
    content.title = "Recording did not start"
    content.body = message
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  func summaryFailed(message: String) {
    let content = UNMutableNotificationContent()
    content.title = "Could not write the notes"
    content.body = message
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  // MARK: - UNUserNotificationCenterDelegate

  /// Show banners + play sound even when our app is "active" (which is
  /// effectively always for an LSUIElement menu-bar app).
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .sound, .list])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    defer { completionHandler() }
    let info = response.notification.request.content.userInfo
    guard let path = info["path"] as? String else { return }
    let url = URL(fileURLWithPath: path)
    // A notes notification reveals the .notes.md file but opens the window on
    // the transcript, which is where the notes are shown.
    let revealURL = (info["revealPath"] as? String).map(URL.init(fileURLWithPath:)) ?? url
    let action = response.actionIdentifier
    if action == copyForAIActionID || action.hasPrefix(handoffActionPrefix) {
      let app = ChatApp(rawValue: String(action.dropFirst(handoffActionPrefix.count)))
      Task { @MainActor in
        let message = app.map { HandoffService.continueIn($0, transcriptURL: url) }
          ?? HandoffService.copyWithInstructions(transcriptURL: url)
        self.handoffPrepared(message)
      }
      return
    }
    switch action {
    case revealActionID:
      NSWorkspace.shared.activateFileViewerSelecting([revealURL])
    case openActionID, UNNotificationDefaultActionIdentifier:
      Task { @MainActor in
        AppState.shared?.openFile(url)
      }
    default:
      break
    }
  }
}
