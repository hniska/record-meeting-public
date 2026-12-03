import AppKit
import Foundation

/// Asks before a recording is thrown away.
///
/// It names the files, because one recording is several of them and the user
/// should see that the transcript and the notes go with the audio.
enum DeleteRecordingPrompt {
  private static let maximumNamesShown = 6

  @MainActor
  static func confirm(files: [URL]) -> Bool {
    let names = files.map(\.lastPathComponent)
    var listed = names.prefix(maximumNamesShown).joined(separator: "\n")
    if names.count > maximumNamesShown {
      listed += "\nand \(names.count - maximumNamesShown) more"
    }

    let alert = NSAlert()
    alert.messageText = names.count == 1
      ? "Move this recording to the Trash?"
      : "Move this recording and its \(names.count - 1) related files to the Trash?"
    alert.informativeText = listed
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Move to Trash")
    alert.addButton(withTitle: "Cancel")
    // Cancel answers Return. A meeting cannot be recorded again, so the safe
    // button is the one a stray keypress hits.
    alert.buttons.first?.keyEquivalent = ""
    alert.buttons.first?.hasDestructiveAction = true
    alert.buttons.last?.keyEquivalent = "\r"

    NSApp.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn
  }
}
