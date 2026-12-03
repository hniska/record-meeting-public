import AppKit
import Foundation

/// Asks for a meeting's title. An alert, so that every place that offers
/// Rename uses the same small call and needs no view state of its own.
enum RenameMeetingPrompt {
  /// The text the user entered, or nil when the user cancelled. An empty text
  /// means "use the date again".
  @MainActor
  static func ask(current: String?, dateTitle: String) -> String? {
    let alert = NSAlert()
    alert.messageText = "Rename this meeting"
    alert.informativeText = "To use the date as the title again, leave this field empty."
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")

    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    field.stringValue = current ?? ""
    field.placeholderString = dateTitle
    alert.accessoryView = field
    alert.window.initialFirstResponder = field

    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return field.stringValue
  }
}
