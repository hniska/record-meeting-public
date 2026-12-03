import AppKit
import Foundation

/// Asks once, before the first download of the on-device speech model.
enum LiveModelPrompt {
  @MainActor
  static func confirmDownload() -> Bool {
    let alert = NSAlert()
    alert.messageText = "Download the speech model?"
    alert.informativeText = """
      The live draft transcript runs on this Mac. It needs a speech model of \
      \(LiveTranscriptStore.modelDownloadSizeText), downloaded once and kept for later.

      The draft is rough. It is there to follow the meeting, not to replace \
      the accurate transcript you get after you stop.
      """
    alert.alertStyle = .informational
    alert.addButton(withTitle: "Download")
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
  }
}
