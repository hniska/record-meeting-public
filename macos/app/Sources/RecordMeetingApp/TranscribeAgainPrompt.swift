import AppKit
import Foundation
import RecordMeetingCore

/// Asks before a final transcript is replaced, and in which language.
enum TranscribeAgainPrompt {
  /// The chosen language, or nil for Cancel.
  @MainActor
  static func ask(writesNotes: Bool, hasNotes: Bool) -> MeetingLanguage? {
    let options = MeetingLanguage.allCases
    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26), pullsDown: false)
    popup.addItems(withTitles: options.map(\.title))
    popup.selectItem(withTitle: MeetingLanguage.current().title)

    let alert = NSAlert()
    alert.messageText = "Transcribe this meeting again?"
    alert.informativeText = TranscribeAgain.message(writesNotes: writesNotes, hasNotes: hasNotes)
    alert.alertStyle = .warning
    alert.accessoryView = popup
    alert.addButton(withTitle: "Transcribe Again")
    alert.addButton(withTitle: "Cancel")
    // Cancel answers Return: this replaces a file and uses AssemblyAI credit.
    alert.buttons.first?.keyEquivalent = ""
    alert.buttons.first?.hasDestructiveAction = true
    alert.buttons.last?.keyEquivalent = "\r"

    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return options[popup.indexOfSelectedItem]
  }
}
