import Foundation

/// The highlights of one kind, under one heading.
public struct CardGroup: Equatable, Sendable, Identifiable {
  public let kind: CardKind
  public let cards: [Card]

  public var id: String { kind.rawValue }

  public var title: String {
    switch kind {
    case .blocker: return "Blockers"
    case .decision: return "Decisions"
    case .action: return "Actions"
    case .risk: return "Risks"
    case .question: return "Questions"
    }
  }
}

/// Groups the cards of a saved meeting, for reading after the meeting. The
/// live feed keeps the order of `CardDeck.visible`, because there the newest
/// item is what matters.
public enum CardGroups {
  private static let readingOrder: [CardKind] = [.blocker, .decision, .action, .risk, .question]

  /// Keeps the order of `cards` inside each kind. A kind with no cards is
  /// left out.
  public static func byKind(_ cards: [Card]) -> [CardGroup] {
    readingOrder.compactMap { kind in
      let matching = cards.filter { $0.kind == kind }
      return matching.isEmpty ? nil : CardGroup(kind: kind, cards: matching)
    }
  }
}
