import Foundation

/// Builds the two placeholders the live-cards prompt needs from a `CardDeck`
/// and the newest draft text.
public enum CardsPrompt {
  /// The model is asked to fill `supersedes` with an id from this list, so it
  /// is kept short enough to actually reread each turn.
  public static let contextLimit = 20

  /// `id | KIND | text` per visible card, in `deck.visible` order (blockers
  /// first, then most recently seen), capped at `limit`. "(none yet)" for an
  /// empty deck rather than an empty string, so the prompt still reads.
  public static func contextText(for deck: CardDeck, limit: Int = contextLimit) -> String {
    let visible = deck.visible.prefix(limit)
    guard !visible.isEmpty else { return "(none yet)" }
    return visible
      .map { "\($0.shortID) | \($0.kind.title.uppercased()) | \($0.text)" }
      .joined(separator: "\n")
  }

  /// Renders the live-cards template with both `{{CARDS}}` and `{{NEW}}`.
  public static func render(template: String, deck: CardDeck, newText: String) -> String {
    PromptTemplate.render(
      template: template,
      values: [
        PromptTemplate.cardsPlaceholder: contextText(for: deck),
        PromptTemplate.newTextPlaceholder: newText,
      ])
  }
}
