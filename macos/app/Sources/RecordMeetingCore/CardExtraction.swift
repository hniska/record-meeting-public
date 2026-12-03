import Foundation

/// What one extraction turn returned, before it is merged into a `CardDeck`.
/// Parsing is defensive: the model is asked for bare JSON but sometimes wraps
/// it in prose or fences, and one bad item should never sink the others.
public struct CardExtraction: Codable, Equatable, Sendable {
  public struct Item: Codable, Equatable, Sendable {
    public var kind: CardKind
    public var text: String
    public var owner: String?
    public var due: String?
    /// A verbatim span the model claims to have copied from the draft.
    /// `CardMerge` is what actually verifies it against the window.
    public var evidence: String
    /// The id of a card this item replaces or restates, if any.
    public var supersedes: String?

    public init(
      kind: CardKind, text: String, owner: String? = nil, due: String? = nil,
      evidence: String, supersedes: String? = nil
    ) {
      self.kind = kind
      self.text = text
      self.owner = owner
      self.due = due
      self.evidence = evidence
      self.supersedes = supersedes
    }
  }

  public var items: [Item]

  public init(items: [Item]) {
    self.items = items
  }

  /// One compact line so it drops straight into `--json-schema`. Kept in
  /// sync with `Item` by hand, since there is only one schema to maintain.
  public static let jsonSchema: String = {
    let kinds = CardKind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
    return """
      {"type":"object","required":["items"],"properties":{"items":{"type":"array","items":\
      {"type":"object","additionalProperties":false,"required":["kind","text","evidence"],\
      "properties":{"kind":{"type":"string","enum":[\(kinds)]},"text":{"type":"string"},\
      "owner":{"type":"string"},"due":{"type":"string"},"evidence":{"type":"string"},\
      "supersedes":{"type":"string"}}}}}}
      """
  }()

  /// Reads whatever the model returned. Nil only when there is no JSON
  /// object to find at all; a valid `{"items":[]}` is a real, empty result.
  /// A malformed item is dropped rather than failing the whole turn, because
  /// one hallucinated field should not cost every other item in the turn.
  public static func decode(_ text: String) -> CardExtraction? {
    var stripped = text
    stripped = stripped.replacingOccurrences(of: "```json", with: "")
    stripped = stripped.replacingOccurrences(of: "```", with: "")
    guard let open = stripped.firstIndex(of: "{"),
          let close = stripped.lastIndex(of: "}"), open < close
    else { return nil }
    let jsonText = String(stripped[open...close])
    guard let data = jsonText.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rawItems = object["items"] as? [[String: Any]]
    else { return nil }
    return CardExtraction(items: rawItems.compactMap(decodeItem))
  }

  private static func decodeItem(_ raw: [String: Any]) -> Item? {
    guard let kindRaw = raw["kind"] as? String, let kind = CardKind(rawValue: kindRaw) else {
      return nil
    }
    guard let text = raw["text"] as? String,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    guard let evidence = raw["evidence"] as? String,
          !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return Item(
      kind: kind, text: text, owner: raw["owner"] as? String, due: raw["due"] as? String,
      evidence: evidence, supersedes: raw["supersedes"] as? String)
  }
}
