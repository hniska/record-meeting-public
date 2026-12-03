import AppKit
import Foundation
import RecordMeetingCore

enum TranscriptionChoice {
  case language(String?)
  case skip
  case cancel
}

/// Asks which language an imported audio file is in.
///
/// A recording asks nothing: it uses the remembered language
/// (`MeetingLanguage`), which the user changes under Recording Options or in
/// Settings, so the global shortcut starts at once. An imported file has no
/// such moment, and may be in another language, so Import Audio still asks.
enum TranscriptionPrompt {
  /// The remembered choice first, so Return accepts what the user nearly
  /// always wants.
  private static func orderedOptions() -> [MeetingLanguage] {
    var ordered = MeetingLanguage.allCases
    let remembered = MeetingLanguage.current()
    if let index = ordered.firstIndex(of: remembered) {
      ordered.insert(ordered.remove(at: index), at: 0)
    }
    return ordered
  }

  private static func index(of response: NSApplication.ModalResponse) -> Int? {
    let responses: [NSApplication.ModalResponse] = [
      .alertFirstButtonReturn,
      .alertSecondButtonReturn,
      .alertThirdButtonReturn,
      NSApplication.ModalResponse(rawValue: 1003),
    ]
    return responses.firstIndex(of: response)
  }

  /// Skipping means "do nothing at all".
  @MainActor
  static func show(copiesIntoLibrary: Bool = false) async -> TranscriptionChoice {
    let ordered = orderedOptions()

    let alert = NSAlert()
    alert.messageText = "Transcribe audio file?"
    alert.informativeText = AudioImport.promptExplanation(copiesIntoLibrary: copiesIntoLibrary)
    for option in ordered {
      alert.addButton(withTitle: option.title)
    }
    alert.addButton(withTitle: "Skip")

    NSApp.activate(ignoringOtherApps: true)
    let response = alert.runModal()

    guard let index = index(of: response), index < ordered.count else { return .skip }
    // Not saved as the default: a one-off file in another language must not
    // change the language of the next recording.
    return .language(ordered[index].code)
  }
}
