import Foundation

/// Whether the Notes tab can offer Generate Notes, and when not, why.
///
/// The notes come from the `claude` CLI on this Mac. Without it the button
/// used to stay enabled and fail only after the click, so a user who never
/// installed Claude Code was offered something that could not work. The
/// caller passes what `ClaudeCodeClient.locateExecutable` found, which keeps
/// this pure and testable.
public enum NotesAvailability: Equatable, Sendable {
  case ready
  /// Notes are written from `.diarized.txt`, never from the live draft.
  case notFinalTranscript
  /// Auto-detect found no CLI in the usual places.
  case cliMissing
  /// The path set in Settings points at nothing.
  case cliPathWrong(String)

  public static let installURL = URL(string: "https://claude.com/product/claude-code")!

  /// A missing CLI comes first: creating the transcript does not fix it.
  public static func resolve(
    executable: URL?, cliPathOverride: String?, isFinalTranscript: Bool
  ) -> NotesAvailability {
    if executable == nil {
      let path = cliPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return path.isEmpty ? .cliMissing : .cliPathWrong(path)
    }
    return isFinalTranscript ? .ready : .notFinalTranscript
  }

  public var canGenerate: Bool { self == .ready }

  /// Show the button (maybe disabled) only when the user can make it work
  /// from this meeting. Without the CLI it is not offered at all.
  public var offersButton: Bool {
    switch self {
    case .ready, .notFinalTranscript: return true
    case .cliMissing, .cliPathWrong: return false
    }
  }

  public var explanation: String {
    switch self {
    case .ready:
      return "Claude Code writes the notes on this Mac, with your own subscription. "
        + "The transcript text is sent to Claude."
    case .notFinalTranscript:
      return "Notes are written from the final transcript. Create the transcript first."
    case .cliMissing:
      return "Notes are written by Claude Code, which is not installed on this Mac. "
        + "Install Claude Code and sign in, then come back to this tab."
    case .cliPathWrong(let path):
      return "Claude Code was not found at \(path). "
        + "Correct the path in Settings, or clear it to find Claude Code automatically."
    }
  }
}
