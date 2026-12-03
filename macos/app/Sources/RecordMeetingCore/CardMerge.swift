import Foundation

/// The heart of the live-cards feature: folds one extraction turn into the
/// running deck. Pure and `Sendable` so it can run off the main actor.
///
/// Matching is by evidence overlap, never by text similarity, because the
/// draft's word error rate makes two independent mentions of the same fact
/// read as different sentences far more often than it makes two different
/// facts share a sentence.
public enum CardMerge {
  public struct Result: Sendable {
    public var deck: CardDeck
    public var droppedForEvidence: Int
    public var added: Int
    public var updated: Int
  }

  public static func apply(
    extraction: CardExtraction, window: EvidenceIndex, deck: CardDeck, now: Date,
    makeID: () -> String = { UUID().uuidString }
  ) -> Result {
    var deck = deck
    let pass = deck.pass + 1
    var droppedForEvidence = 0
    var added = 0
    var updated = 0
    // Cards matched earlier in this same pass: a second item that lands on
    // one only widens its evidence, it never promotes or bumps it twice.
    var matchedThisPass = Set<Int>()

    for item in extraction.items {
      guard let hit = Evidence.locate(span: item.evidence, in: window) else {
        droppedForEvidence += 1
        continue
      }

      if let idx = findMatch(item: item, hit: hit, deck: deck, window: window) {
        if matchedThisPass.contains(idx) {
          if !deck.cards[idx].evidence.contains(item.evidence) {
            deck.cards[idx].evidence.append(item.evidence)
          }
          continue
        }
        matchedThisPass.insert(idx)
        deck.cards[idx] = merged(card: deck.cards[idx], item: item, pass: pass, now: now)
        updated += 1
        continue
      }

      if let prefix = item.supersedes,
         let old = deck.card(idPrefix: prefix), !isSuperseded(old.status) {
        let newID = makeID()
        let newCard = Card(
          id: newID, kind: item.kind, text: item.text, owner: item.owner, due: item.due,
          evidence: [item.evidence], startSeconds: hit.startSeconds, status: .confirmed,
          firstSeenPass: pass, lastSeenPass: pass, createdAt: now, updatedAt: now)
        deck.cards.append(newCard)
        matchedThisPass.insert(deck.cards.count - 1)
        if let oldIndex = deck.cards.firstIndex(where: { $0.id == old.id }) {
          deck.cards[oldIndex].status = .superseded(by: newID)
          deck.cards[oldIndex].updatedAt = now
        }
        added += 1
        continue
      }

      let newCard = Card(
        id: makeID(), kind: item.kind, text: item.text, owner: item.owner, due: item.due,
        evidence: [item.evidence], startSeconds: hit.startSeconds, status: .provisional,
        firstSeenPass: pass, lastSeenPass: pass, createdAt: now, updatedAt: now)
      deck.cards.append(newCard)
      matchedThisPass.insert(deck.cards.count - 1)
      added += 1
    }

    // A provisional card nobody contradicted survives on its own: one clean
    // further pass is as good as a re-derivation.
    for i in deck.cards.indices where deck.cards[i].status == .provisional {
      if deck.cards[i].firstSeenPass < pass {
        deck.cards[i].status = .confirmed
      }
    }

    deck.pass = pass
    return Result(deck: deck, droppedForEvidence: droppedForEvidence, added: added, updated: updated)
  }

  private static func merged(card: Card, item: CardExtraction.Item, pass: Int, now: Date) -> Card {
    var card = card
    if !card.evidence.contains(item.evidence) {
      card.evidence.append(item.evidence)
    }
    if item.text.count > card.text.count {
      card.text = item.text
    }
    if card.owner == nil { card.owner = item.owner }
    if card.due == nil { card.due = item.due }
    card.lastSeenPass = pass
    card.updatedAt = now
    if item.kind != card.kind {
      // A contradiction: the model now disagrees with itself about what
      // this evidence means, so the card starts its confirmation over.
      card.kind = item.kind
      card.status = .provisional
      card.firstSeenPass = pass
    } else if card.status == .provisional {
      card.status = .confirmed
    }
    return card
  }

  private static func isSuperseded(_ status: CardStatus) -> Bool {
    if case .superseded = status { return true }
    return false
  }

  /// The existing card, if any, that `item` is the same claim as. Evidence
  /// overlap only: either an existing span still locates in this window with
  /// a segment range that overlaps the new hit's (extended by one segment on
  /// each side, so a claim split across a boundary still matches), or the
  /// two spans' normalised tokens contain one another as a contiguous run.
  private static func findMatch(
    item: CardExtraction.Item, hit: EvidenceHit, deck: CardDeck, window: EvidenceIndex
  ) -> Int? {
    for (index, card) in deck.cards.enumerated() {
      if isSuperseded(card.status) { continue }
      for span in card.evidence {
        if let existingHit = Evidence.locate(span: span, in: window), overlaps(existingHit, hit) {
          return index
        }
        if tokensContainEachOther(span, item.evidence) {
          return index
        }
      }
    }
    return nil
  }

  private static func overlaps(_ existing: EvidenceHit, _ new: EvidenceHit) -> Bool {
    let lower = existing.firstSegment - 1
    let upper = existing.lastSegment + 1
    return lower <= new.lastSegment && new.firstSegment <= upper
  }

  private static func tokensContainEachOther(_ a: String, _ b: String) -> Bool {
    let ta = Evidence.tokens(a)
    let tb = Evidence.tokens(b)
    guard ta.count >= 3, tb.count >= 3 else { return false }
    return containsContiguous(ta, tb) || containsContiguous(tb, ta)
  }

  private static func containsContiguous(_ haystack: [String], _ needle: [String]) -> Bool {
    guard !needle.isEmpty, needle.count <= haystack.count else { return false }
    for start in 0...(haystack.count - needle.count) {
      if Array(haystack[start..<(start + needle.count)]) == needle { return true }
    }
    return false
  }
}
