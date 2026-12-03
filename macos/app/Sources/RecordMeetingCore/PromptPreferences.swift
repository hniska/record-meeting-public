import Foundation

/// The three prompts the app sends, each user-editable in Settings.
///
/// They are kept apart because they are different jobs. `copyForAI` goes to a
/// chat where the user can answer a follow-up question; `meetingNotes` runs as
/// a single headless turn where nobody can; `rollingNotes` folds new draft
/// text into a running summary during the meeting.
public enum PromptKind: String, CaseIterable, Sendable {
  case copyForAI
  case meetingNotes
  case rollingNotes
  case liveCards
  case liveCleanup

  /// Label for the Settings picker.
  public var title: String {
    switch self {
    case .copyForAI: return "Copy for AI"
    case .meetingNotes: return "Meeting notes"
    case .rollingNotes: return "Rolling notes"
    case .liveCards: return "Live cards"
    case .liveCleanup: return "Live cleanup"
    }
  }

  /// One line telling the user where this prompt is used.
  public var explanation: String {
    switch self {
    case .copyForAI:
      return "Used with the transcript by \"Copy for AI\" and \"Open in\" in the transcript window."
    case .meetingNotes:
      return "Sent to Claude Code by \"Summarize\" to write the .notes.md file beside the recording."
    case .rollingNotes:
      return "Sent to Claude Code every few minutes while recording, to update the notes in the panel."
    case .liveCards:
      return "Sent to Claude Code every few minutes while recording, to extract decisions, actions, "
        + "risks, blockers and questions into cards."
    case .liveCleanup:
      return "Sent to the on-device model every few seconds while recording, to remove fillers and "
        + "correct punctuation and capitals in the live draft."
    }
  }

  /// Placeholders this prompt cannot do its job without. Missing ones are a
  /// warning in Settings, never a block: `PromptTemplate.render` still
  /// produces usable output without them.
  public var requiredPlaceholders: [String] {
    switch self {
    case .copyForAI, .meetingNotes:
      return [PromptTemplate.placeholder]
    case .rollingNotes:
      return [PromptTemplate.summaryPlaceholder, PromptTemplate.newTextPlaceholder]
    case .liveCards:
      return [PromptTemplate.cardsPlaceholder, PromptTemplate.newTextPlaceholder]
    case .liveCleanup:
      return [PromptTemplate.textPlaceholder, PromptTemplate.languagePlaceholder]
    }
  }

  /// `copyForAI` keeps the key earlier versions wrote, so a prompt the user
  /// already customised survives the upgrade.
  var storageKey: String {
    switch self {
    case .copyForAI: return "copyPromptTemplate"
    case .meetingNotes: return "notesPromptTemplate"
    case .rollingNotes: return "rollingPromptTemplate"
    case .liveCards: return "liveCardsPromptTemplate"
    case .liveCleanup: return "liveCleanupPromptTemplate"
    }
  }
}

/// User-editable prompt templates, persisted in UserDefaults.
///
/// Like `LivePreferences` this takes the store as an argument so tests can
/// pass their own suite instead of writing to the real preferences.
public enum PromptPreferences {
  public static func defaultTemplate(for kind: PromptKind) -> String {
    switch kind {
    case .copyForAI: return PromptTemplate.defaultTemplate
    case .meetingNotes: return PromptTemplate.defaultNotesTemplate
    case .rollingNotes: return PromptTemplate.defaultRollingTemplate
    case .liveCards: return PromptTemplate.defaultCardsTemplate
    case .liveCleanup: return PromptTemplate.defaultCleanupTemplate
    }
  }

  public static func template(
    for kind: PromptKind, in defaults: UserDefaults = .standard
  ) -> String {
    let stored = defaults.string(forKey: kind.storageKey)
    guard let stored, !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return defaultTemplate(for: kind)
    }
    return stored
  }

  /// Storing an empty or whitespace-only template removes the key, so
  /// clearing the editor means the same thing as "Restore default".
  public static func set(
    _ text: String, for kind: PromptKind, in defaults: UserDefaults = .standard
  ) {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      defaults.removeObject(forKey: kind.storageKey)
    } else {
      defaults.set(text, forKey: kind.storageKey)
    }
  }

  public static func reset(_ kind: PromptKind, in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: kind.storageKey)
  }

  /// Which required placeholders the given text is missing, in the order the
  /// kind declares them. Empty means the template is complete.
  public static func missingPlaceholders(in text: String, for kind: PromptKind) -> [String] {
    kind.requiredPlaceholders.filter { !text.contains($0) }
  }
}
