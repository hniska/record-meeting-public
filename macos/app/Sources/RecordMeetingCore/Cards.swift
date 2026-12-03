import Foundation

/// What kind of thing a card is. Five kinds only: a feed with more categories
/// than a person can keep in mind stops being read.
public enum CardKind: String, Codable, CaseIterable, Sendable {
  case decision, action, risk, blocker, question

  /// Blockers sit on top of the feed whatever their age: they are the items
  /// the user can still do something about while the meeting runs.
  public var sortRank: Int { self == .blocker ? 0 : 1 }

  public var title: String {
    switch self {
    case .decision: return "Decision"
    case .action: return "Action"
    case .risk: return "Risk"
    case .blocker: return "Blocker"
    case .question: return "Question"
    }
  }
}

/// Where a card is in its life. Nothing is ever deleted: a card that turned
/// out to be wrong is superseded by the one that replaced it, and the chain
/// stays in the file because the change of mind is often the interesting part.
public enum CardStatus: Equatable, Sendable, Codable {
  /// Seen once. Not shown until a later turn re-derives it or leaves it
  /// standing; most hallucinated items do not survive the next turn.
  case provisional
  case confirmed
  case superseded(by: String)

  private enum CodingKeys: String, CodingKey { case state, by }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let state = try c.decode(String.self, forKey: .state)
    switch state {
    case "provisional": self = .provisional
    case "confirmed": self = .confirmed
    case "superseded": self = .superseded(by: try c.decode(String.self, forKey: .by))
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .state, in: c, debugDescription: "unknown card status \(state)")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .provisional: try c.encode("provisional", forKey: .state)
    case .confirmed: try c.encode("confirmed", forKey: .state)
    case .superseded(let by):
      try c.encode("superseded", forKey: .state)
      try c.encode(by, forKey: .by)
    }
  }
}

/// One item extracted from the meeting, with the words it rests on.
public struct Card: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var kind: CardKind
  public var text: String
  public var owner: String?
  public var due: String?
  /// Verbatim spans from the draft, one per turn that produced the card.
  public var evidence: [String]
  /// Media clock of the first evidence, for seeking the audio.
  public var startSeconds: Double?
  public var status: CardStatus
  public var firstSeenPass: Int
  public var lastSeenPass: Int
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: String, kind: CardKind, text: String, owner: String?, due: String?,
    evidence: [String], startSeconds: Double?, status: CardStatus,
    firstSeenPass: Int, lastSeenPass: Int, createdAt: Date, updatedAt: Date
  ) {
    self.id = id
    self.kind = kind
    self.text = text
    self.owner = owner
    self.due = due
    self.evidence = evidence
    self.startSeconds = startSeconds
    self.status = status
    self.firstSeenPass = firstSeenPass
    self.lastSeenPass = lastSeenPass
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  /// The first characters of the id, enough to name the card in a prompt.
  public var shortID: String { String(id.prefix(8)) }
}

/// Every card of one recording, the file written beside the audio.
public struct CardDeck: Codable, Equatable, Sendable {
  public static let currentVersion = 1

  public var version: Int
  public var cards: [Card]
  /// How many extraction turns have been merged. A turn whose output could
  /// not be read does not count.
  public var pass: Int

  public init(cards: [Card] = [], pass: Int = 0) {
    self.version = Self.currentVersion
    self.cards = cards
    self.pass = pass
  }

  /// What the feed shows: confirmed cards that have not been replaced,
  /// blockers first, then newest first. The order is total, so a redraw
  /// never reshuffles cards that did not change.
  public var visible: [Card] {
    cards
      .filter { $0.status == .confirmed }
      .sorted { a, b in
        if a.kind.sortRank != b.kind.sortRank { return a.kind.sortRank < b.kind.sortRank }
        if a.lastSeenPass != b.lastSeenPass { return a.lastSeenPass > b.lastSeenPass }
        if a.firstSeenPass != b.firstSeenPass { return a.firstSeenPass > b.firstSeenPass }
        return a.id < b.id
      }
  }

  /// The card whose id starts with `prefix`, as the model refers to them.
  public func card(idPrefix prefix: String) -> Card? {
    guard !prefix.isEmpty else { return nil }
    return cards.first { $0.id.hasPrefix(prefix) }
  }
}
