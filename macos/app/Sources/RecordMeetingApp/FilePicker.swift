import AppKit
import RecordMeetingCore

enum AudioFilePicker {
  /// Presents an open panel for choosing an existing audio file to transcribe.
  /// Returns the chosen file, or nil if the user cancels.
  @MainActor
  static func pick() -> URL? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowedContentTypes = AudioFileTypes.allowed
    panel.prompt = "Transcribe"
    panel.message = "Choose an audio file to transcribe"
    return panel.runModal() == .OK ? panel.url : nil
  }
}
