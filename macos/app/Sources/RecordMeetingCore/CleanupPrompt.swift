import Foundation

/// Builds the live-cleanup prompt: the lines to correct, numbered, plus the
/// spoken language.
///
/// Deliberately does **not** go through
/// `PromptTemplate.render(template:values:)`. That function returns as soon
/// as *any one* placeholder substitutes, so a template naming
/// `{{LANGUAGE}}` but not `{{TEXT}}` would substitute the language, stop, and
/// silently send no transcript at all. Here `{{LANGUAGE}}` and `{{TEXT}}` are
/// substituted as two separate, unconditional steps.
public enum CleanupPrompt {
  /// `"sv"` -> `"Swedish"`; an unlisted code or no choice at all reads as
  /// `"spoken"` rather than guessing wrong - the probes found naming the
  /// language in English mattered, not that every language be named.
  public static func languageName(for code: String?) -> String {
    switch code {
    case "sv": return "Swedish"
    case "en": return "English"
    case "no": return "Norwegian"
    case "da": return "Danish"
    case "fi": return "Finnish"
    case "de": return "German"
    default: return "spoken"
    }
  }

  /// Numbers `lines` "1. ", "2. " etc., substitutes `{{LANGUAGE}}`
  /// everywhere it appears, then substitutes `{{TEXT}}` if the template has
  /// it or appends the numbered block after a blank line if it does not - so
  /// a template the user emptied or edited past recognition still sends the
  /// lines exactly once.
  public static func render(template: String, language: String?, lines: [String]) -> String {
    let numbered = lines.enumerated()
      .map { "\($0.offset + 1). \($0.element)" }
      .joined(separator: "\n")

    let withLanguage = template.replacingOccurrences(
      of: PromptTemplate.languagePlaceholder, with: languageName(for: language))

    guard withLanguage.contains(PromptTemplate.textPlaceholder) else {
      let trimmed = withLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? numbered : trimmed + "\n\n" + numbered
    }
    return withLanguage.replacingOccurrences(of: PromptTemplate.textPlaceholder, with: numbered)
  }
}
