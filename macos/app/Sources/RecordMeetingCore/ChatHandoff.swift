import Foundation

/// A desktop chat app the transcript window can hand a transcript to.
///
/// Neither app has an API for this. Both register for "All Files", so opening
/// a file with the app attaches it to the message being written, with no size
/// limit. A link fills in the message box: see `ChatHandoff`.
public enum ChatApp: String, CaseIterable, Sendable {
  case claude
  case chatGPT

  public var displayName: String {
    switch self {
    case .claude: return "Claude"
    case .chatGPT: return "ChatGPT"
    }
  }

  /// In preference order. The ChatGPT desktop app took the Codex bundle ID
  /// when the two merged; older installs still carry `com.openai.chat`.
  public var bundleIdentifiers: [String] {
    switch self {
    case .claude: return ["com.anthropic.claudefordesktop"]
    case .chatGPT: return ["com.openai.codex", "com.openai.chat"]
    }
  }
}

/// The transcript goes to the chat app as an attachment, the prompt in the
/// message box through a new-chat link:
/// - Claude: `claude://claude.ai/new?q=` (documented).
/// - ChatGPT: `codex://new?mode=chat&prompt=`. Not documented; found in the
///   app's own deep-link parser (Electron build, bundle ID `com.openai.codex`,
///   August 2026). An update can remove it. The older `com.openai.chat` build
///   has no such link, so there the prompt goes on the clipboard.
///
/// The transcript never goes in the link: Claude cuts the text after about
/// 14,400 characters, without a warning (measured), which drops the end of
/// any meeting longer than about 15 minutes.
public enum ChatHandoff {
  /// The longest prompt put in a link, in characters. Below Claude's measured
  /// cut (between 14,380 and 14,446) with a margin.
  public static let linkLimit = 13_000

  /// The prompt template with `{{TRANSCRIPT}}` replaced by a pointer to the
  /// attachment, e.g. "See the attached file meeting_x.diarized.txt."
  public static func prompt(template: String, attachmentName: String) -> String {
    PromptTemplate.render(
      template: template, transcript: "See the attached file \(attachmentName).")
  }

  /// A link that opens a new conversation with `prompt` in the message box,
  /// in the app with this bundle ID. Nil when the app has no such link, or
  /// when the prompt is too long and would be cut.
  public static func newChatURL(bundleIdentifier: String, prompt: String) -> URL? {
    guard prompt.count <= linkLimit else { return nil }
    let base: String
    switch bundleIdentifier {
    case "com.anthropic.claudefordesktop": base = "claude://claude.ai/new?q="
    case "com.openai.codex": base = "codex://new?mode=chat&prompt="
    default: return nil
    }
    let unreserved = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    guard let encoded = prompt.addingPercentEncoding(withAllowedCharacters: unreserved) else {
      return nil
    }
    return URL(string: base + encoded)
  }
}

/// How one "Continue in…" reaches a chat app, and what the user is told.
///
/// Opening an app is not sending. The feedback says what was prepared and
/// what the user must still check, and never that anything was sent: the
/// app can ignore a link, and a file opened with it can land in another
/// conversation.
public struct HandoffPlan: Equatable, Sendable {
  public enum Route: Equatable, Sendable {
    /// Open the new-chat link (prompt in the message box), then the file.
    case linkThenFile(URL)
    /// No usable link: the prompt goes on the clipboard, then the file.
    case clipboardThenFile
    /// The app is not installed: open its website. A website cannot receive
    /// the file, so the full text goes on the clipboard.
    case webThenClipboard(URL)
  }

  public enum Clipboard: Equatable, Sendable {
    case nothing
    case prompt
    case promptWithTranscript
  }

  public let route: Route
  public let clipboard: Clipboard
  public let feedback: String

  /// `installedBundleIdentifier` is the build found on this Mac, or nil.
  public static func make(
    app: ChatApp, installedBundleIdentifier: String?, prompt: String
  ) -> HandoffPlan {
    let name = app.displayName
    guard let bundleIdentifier = installedBundleIdentifier else {
      return HandoffPlan(
        route: .webThenClipboard(app.webURL), clipboard: .promptWithTranscript,
        feedback: "\(name) opens in your browser. The instructions and the full transcript "
          + "are on the clipboard: press ⌘V there, then send.")
    }
    guard let link = ChatHandoff.newChatURL(bundleIdentifier: bundleIdentifier, prompt: prompt) else {
      return HandoffPlan(
        route: .clipboardThenFile, clipboard: .prompt,
        feedback: "The instructions are on the clipboard. In \(name), press ⌘V, "
          + "check that the transcript file is attached, then send.")
    }
    // The ChatGPT link is undocumented and can stop working after an update,
    // which leaves an empty message box. The clipboard is the way back.
    if app == .chatGPT {
      return HandoffPlan(
        route: .linkThenFile(link), clipboard: .prompt,
        feedback: "\(name) is open with the instructions. They are also on the clipboard: "
          + "if the message box is empty, press ⌘V. Check that the transcript file is attached, then send.")
    }
    return HandoffPlan(
      route: .linkThenFile(link), clipboard: .nothing,
      feedback: "\(name) is open with the instructions. "
        + "Check that the transcript file is attached, then send.")
  }
}

extension ChatApp {
  /// Where to go without the desktop app.
  public var webURL: URL {
    switch self {
    case .claude: return URL(string: "https://claude.ai/new")!
    case .chatGPT: return URL(string: "https://chatgpt.com/")!
    }
  }
}

/// Which text of a meeting goes to an assistant.
public enum HandoffSource {
  /// The final transcript when it exists. Otherwise the live draft, marked as
  /// a draft, so a meeting without a final transcript (transcription off, no
  /// key, a failure) can still be handed on. Nil when there is no text.
  public static func best(for audioURL: URL) -> (url: URL, isDraft: Bool)? {
    let fm = FileManager.default
    if fm.fileExists(atPath: audioURL.diarizedTranscriptURL.path) {
      return (audioURL.diarizedTranscriptURL, false)
    }
    if fm.fileExists(atPath: audioURL.liveTranscriptURL.path) {
      return (audioURL.liveTranscriptURL, true)
    }
    return nil
  }
}
