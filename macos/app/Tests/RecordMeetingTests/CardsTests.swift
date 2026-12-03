import Foundation
import RecordMeetingCore

// Checks for steps 4-6 of the live-cards plan: CardExtraction (parsing what
// the model returns), CardMerge (the dedup/confirmation heart), and the
// prompt pieces that ask for cards in the first place. Kept in its own file
// (rather than appended to main.swift) so a parallel change to main.swift
// does not conflict here; `runCardsTests()` is called once from main.swift.

/// A card with sensible defaults, so a check names only what it is about.
/// (Not the `card(...)` helper in main.swift — that one is file-private.)
private func cardsTestCard(
  _ id: String, _ kind: CardKind, _ text: String = "text",
  status: CardStatus = .confirmed, evidence: [String] = ["evidence"],
  startSeconds: Double? = nil, first: Int = 1, last: Int = 1
) -> Card {
  Card(
    id: id, kind: kind, text: text, owner: nil, due: nil,
    evidence: evidence, startSeconds: startSeconds, status: status,
    firstSeenPass: first, lastSeenPass: last,
    createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
}

func runCardsTests() {
  // MARK: - CardExtraction: reading what the model returned

  do {
    section("CardExtraction decodes a bare JSON object")
    let text = """
      {"items":[{"kind":"decision","text":"Use Postgres","evidence":"we will use postgres for storage"}]}
      """
    let extraction = CardExtraction.decode(text)
    check(extraction?.items.count == 1, "one item is read")
    check(extraction?.items.first?.kind == .decision, "kind is decoded")
    check(extraction?.items.first?.text == "Use Postgres", "text is decoded")
    check(extraction?.items.first?.evidence == "we will use postgres for storage",
          "evidence is decoded")
  }

  do {
    section("CardExtraction strips fences and prose around the JSON")
    let text = """
      Sure, here you go:
      ```json
      {"items":[{"kind":"action","text":"Ship the report","owner":"Alex","evidence":"alex will send the report by friday"}]}
      ```
      Let me know if you need anything else.
      """
    let extraction = CardExtraction.decode(text)
    check(extraction?.items.count == 1, "the fenced object is still found")
    check(extraction?.items.first?.owner == "Alex", "optional fields survive the fence stripping")
  }

  do {
    section("CardExtraction drops an item with an unknown kind, keeps the rest")
    let text = """
      {"items":[
        {"kind":"action","text":"A","evidence":"the first valid piece of evidence"},
        {"kind":"urgent","text":"B","evidence":"an item with a kind nobody asked for"},
        {"kind":"risk","text":"C","evidence":"the third valid piece of evidence"}
      ]}
      """
    let extraction = CardExtraction.decode(text)
    check(extraction?.items.count == 2, "the unknown-kind item is dropped, the other two survive")
    check(extraction?.items.map(\.text) == ["A", "C"], "in their original order")
  }

  do {
    section("CardExtraction drops an item with empty evidence")
    let text = """
      {"items":[
        {"kind":"decision","text":"Kept","evidence":"there is real evidence right here"},
        {"kind":"decision","text":"Dropped","evidence":"   "}
      ]}
      """
    let extraction = CardExtraction.decode(text)
    check(extraction?.items.count == 1, "the empty-evidence item is dropped")
    check(extraction?.items.first?.text == "Kept", "the other item survives")
  }

  do {
    section("CardExtraction returns nil, not empty, for unparseable text")
    check(CardExtraction.decode("the model just chatted instead of answering") == nil,
          "no JSON object anywhere means nil")
    check(CardExtraction.decode("") == nil, "an empty string is also nil")
  }

  do {
    section("CardExtraction reads an explicit empty result")
    let extraction = CardExtraction.decode(#"{"items":[]}"#)
    check(extraction != nil, "a valid empty object is not nil")
    check(extraction?.items.isEmpty == true, "and has no items")
  }

  do {
    section("CardExtraction.jsonSchema is valid, compact JSON naming all five kinds")
    check(!CardExtraction.jsonSchema.contains("\n"), "one line, fit for a command-line flag")
    let data = CardExtraction.jsonSchema.data(using: .utf8)!
    let parsed = try? JSONSerialization.jsonObject(with: data)
    check(parsed != nil, "the schema itself parses as JSON")
    for kind in CardKind.allCases {
      check(CardExtraction.jsonSchema.contains("\"\(kind.rawValue)\""),
            "schema names kind \(kind.rawValue)")
    }
  }

  // MARK: - CardMerge: the dedup / confirmation heart

  do {
    section("CardMerge: a provisional item is not visible after one pass, but is in cards")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "we decided to delay the launch until friday",
                  isConfirmed: true)
    ])
    let extraction = CardExtraction(items: [
      CardExtraction.Item(kind: .decision, text: "Delay launch",
                           evidence: "we decided to delay the launch until friday")
    ])
    let result = CardMerge.apply(
      extraction: extraction, window: window, deck: CardDeck(), now: Date())
    check(result.deck.visible.isEmpty, "a first-seen item is not shown yet")
    check(result.deck.cards.count == 1, "but it is kept in the deck")
    check(result.deck.cards.first?.status == .provisional, "as provisional")
    check(result.added == 1 && result.updated == 0, "counted as an addition")
  }

  do {
    section("CardMerge: the same item re-derived in pass 2 is confirmed and appears once")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "we decided to delay the launch until friday",
                  isConfirmed: true)
    ])
    let extraction = CardExtraction(items: [
      CardExtraction.Item(kind: .decision, text: "Delay launch",
                           evidence: "we decided to delay the launch until friday")
    ])
    let pass1 = CardMerge.apply(extraction: extraction, window: window, deck: CardDeck(), now: Date())
    let pass2 = CardMerge.apply(
      extraction: extraction, window: window, deck: pass1.deck, now: Date())
    check(pass2.deck.cards.count == 1, "still one card, not a duplicate")
    check(pass2.deck.visible.count == 1, "now visible")
    check(pass2.deck.cards.first?.status == .confirmed, "re-derivation confirms it")
    check(pass2.updated == 1 && pass2.added == 0, "counted as an update, not an addition")
  }

  do {
    section("CardMerge: a quiet card is confirmed after one further pass even without re-derivation")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "we decided to delay the launch until friday",
                  isConfirmed: true),
      // A buffer segment: the ±1-segment overlap tolerance in CardMerge is
      // meant for a claim split across one boundary, not for two genuinely
      // unrelated segments that merely sit next to each other.
      LiveSegment(speaker: .others, startSeconds: 20, text: "moving on to the next topic on the agenda",
                  isConfirmed: true),
      LiveSegment(speaker: .others, startSeconds: 40,
                  text: "vendor contract renewal looks troubling and remains unresolved",
                  isConfirmed: true),
    ])
    let firstItem = CardExtraction.Item(kind: .decision, text: "Delay launch",
                                         evidence: "we decided to delay the launch until friday")
    let pass1 = CardMerge.apply(
      extraction: CardExtraction(items: [firstItem]), window: window, deck: CardDeck(), now: Date())
    check(pass1.deck.cards.first?.status == .provisional, "sanity: still provisional after pass 1")

    let secondItem = CardExtraction.Item(kind: .risk, text: "Vendor contract",
                                          evidence: "vendor contract renewal looks troubling and remains unresolved")
    let pass2 = CardMerge.apply(
      extraction: CardExtraction(items: [secondItem]), window: window, deck: pass1.deck, now: Date())
    let quietCard = pass2.deck.cards.first { $0.text == "Delay launch" }
    check(quietCard?.status == .confirmed,
          "the quiet card survived a further pass with something else in it, so it is confirmed")
    let newCard = pass2.deck.cards.first { $0.text == "Vendor contract" }
    check(newCard?.status == .provisional, "the card just seen this pass is still provisional itself")
  }

  do {
    section("CardMerge: two duplicate items with the same evidence in one turn leave one provisional card")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "we decided to delay the launch until friday",
                  isConfirmed: true)
    ])
    let item = CardExtraction.Item(kind: .decision, text: "Delay launch",
                                    evidence: "we decided to delay the launch until friday")
    let result = CardMerge.apply(
      extraction: CardExtraction(items: [item, item]), window: window, deck: CardDeck(), now: Date())
    check(result.deck.cards.count == 1, "one card, not two")
    check(result.deck.cards.first?.status == .provisional,
          "the duplicate only appends its span; it does not count as a promoting re-derivation")
    check(result.deck.cards.first?.evidence.count == 1, "and the span is deduplicated too")
  }

  do {
    section("CardMerge: evidence not in the window is dropped and the deck is otherwise untouched")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "we decided to delay the launch until friday",
                  isConfirmed: true)
    ])
    let item = CardExtraction.Item(kind: .decision, text: "Made up",
                                    evidence: "this exact sentence never appeared anywhere near here")
    let deck = CardDeck(cards: [], pass: 5)
    let result = CardMerge.apply(
      extraction: CardExtraction(items: [item]), window: window, deck: deck, now: Date())
    check(result.droppedForEvidence == 1, "the hallucinated item is counted as dropped")
    check(result.deck.cards.isEmpty, "the deck gains nothing from it")
    check(result.deck.pass == 6, "but the pass still advances: this was a real, parseable turn")
  }

  do {
    section("CardMerge: overlapping evidence in the same segment merges rather than duplicating")
    let segmentText =
      "we decided to delay the launch until friday because of the vendor issue and need a new plan"
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: segmentText, isConfirmed: true)
    ])
    let firstItem = CardExtraction.Item(
      kind: .decision, text: "Delay launch",
      evidence: "we decided to delay the launch until friday")
    let pass1 = CardMerge.apply(
      extraction: CardExtraction(items: [firstItem]), window: window, deck: CardDeck(), now: Date())

    let secondItem = CardExtraction.Item(
      kind: .decision, text: "Delay launch because of vendor issue, need a new plan",
      evidence: "because of the vendor issue and need a new plan")
    let pass2 = CardMerge.apply(
      extraction: CardExtraction(items: [secondItem]), window: window, deck: pass1.deck, now: Date())

    check(pass2.deck.cards.count == 1, "still one card: the second span overlaps the first's segment")
    check(pass2.deck.cards.first?.text == secondItem.text, "the longer text wins")
    check(pass2.deck.cards.first?.evidence.count == 2, "both spans are kept as evidence")
    check(pass2.deck.cards.first?.lastSeenPass == 2, "lastSeenPass is bumped")
  }

  do {
    section("CardMerge: supersedes marks the old card superseded, the new one confirmed at once")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "we will switch to postgres for the database",
                  isConfirmed: true)
    ])
    let oldCard = cardsTestCard(
      "aaaa1111-old-sqlite-card", .decision, "Use SQLite", evidence: ["some unrelated old evidence line"])
    let deck = CardDeck(cards: [oldCard], pass: 1)
    let item = CardExtraction.Item(
      kind: .decision, text: "Use Postgres instead",
      evidence: "we will switch to postgres for the database", supersedes: "aaaa1111")
    let result = CardMerge.apply(
      extraction: CardExtraction(items: [item]), window: window, deck: deck, now: Date())

    check(result.deck.cards.count == 2, "both the old and new card are kept")
    let newCard = result.deck.cards.first { $0.id != oldCard.id }
    check(newCard?.status == .confirmed, "the new card is confirmed immediately, no waiting turn")
    let updatedOld = result.deck.cards.first { $0.id == oldCard.id }
    check(updatedOld?.status == .superseded(by: newCard?.id ?? ""), "the old one is superseded by it")
    check(result.deck.visible.map(\.id) == [newCard?.id], "only the new card shows in the feed")
  }

  do {
    section("CardMerge: a kind flip on the same evidence resets the card to provisional")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5, text: "the staging environment is completely down",
                  isConfirmed: true)
    ])
    let existing = cardsTestCard(
      "risk-card-id", .risk, "Staging down",
      status: .confirmed, evidence: ["the staging environment is completely down"],
      first: 1, last: 2)
    let deck = CardDeck(cards: [existing], pass: 2)
    let item = CardExtraction.Item(
      kind: .blocker, text: "Staging is blocking work",
      evidence: "the staging environment is completely down")
    let result = CardMerge.apply(
      extraction: CardExtraction(items: [item]), window: window, deck: deck, now: Date())

    let card = result.deck.cards.first
    check(card?.kind == .blocker, "the kind is updated to the new, contradicting one")
    check(card?.status == .provisional, "a contradiction restarts confirmation")
    check(card?.firstSeenPass == result.deck.pass, "the pass count restarts too")
  }

  do {
    section("CardMerge: startSeconds on a new card comes from the segment the evidence sits in")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 10, text: "good morning everyone welcome to the call",
                  isConfirmed: true),
      LiveSegment(speaker: .others, startSeconds: 45, text: "we will ship the new dashboard next week for real",
                  isConfirmed: true),
      LiveSegment(speaker: .others, startSeconds: 80, text: "thanks everyone see you next time bye now",
                  isConfirmed: true),
    ])
    let item = CardExtraction.Item(
      kind: .decision, text: "Ship dashboard",
      evidence: "we will ship the new dashboard next week")
    let result = CardMerge.apply(
      extraction: CardExtraction(items: [item]), window: window, deck: CardDeck(), now: Date())
    check(result.deck.cards.first?.startSeconds == 45,
          "the evidence sits in the second segment, so that segment's start time is used")
  }

  do {
    section("CardMerge: makeID is used to mint new card ids")
    let window = EvidenceIndex(segments: [
      LiveSegment(speaker: .others, startSeconds: 5,
                  text: "we decided to delay the launch until friday", isConfirmed: true),
      // Buffer segment, as above, so the two items' hits are far enough
      // apart that the ±1-segment overlap tolerance does not merge them.
      LiveSegment(speaker: .others, startSeconds: 20,
                  text: "moving on to the next topic on the agenda", isConfirmed: true),
      LiveSegment(speaker: .others, startSeconds: 90,
                  text: "separately the office lease renewal is due next quarter", isConfirmed: true),
    ])
    let items = [
      CardExtraction.Item(kind: .decision, text: "Delay launch",
                           evidence: "we decided to delay the launch until friday"),
      CardExtraction.Item(kind: .risk, text: "Lease renewal",
                           evidence: "separately the office lease renewal is due next quarter"),
    ]
    var counter = 0
    let result = CardMerge.apply(
      extraction: CardExtraction(items: items), window: window, deck: CardDeck(), now: Date(),
      makeID: { counter += 1; return "id-\(counter)" })
    check(Set(result.deck.cards.map(\.id)) == ["id-1", "id-2"], "both new cards use the injected ids")
  }

  // MARK: - Prompt pieces for live cards

  do {
    section("PromptTemplate has the cards placeholder, system prompt and default template")
    check(PromptTemplate.cardsPlaceholder == "{{CARDS}}", "the placeholder token")
    check(PromptTemplate.cardsSystemPrompt.contains("JSON"), "the system prompt mentions JSON")
    check(PromptTemplate.defaultCardsTemplate.contains(PromptTemplate.cardsPlaceholder),
          "the default template includes {{CARDS}}")
    check(PromptTemplate.defaultCardsTemplate.contains(PromptTemplate.newTextPlaceholder),
          "and {{NEW}}")
    for kind in ["decision", "action", "risk", "blocker", "question"] {
      check(PromptTemplate.defaultCardsTemplate.contains(kind),
            "the template mentions the \(kind) kind")
    }
  }

  do {
    section("PromptKind.liveCards has its own storage key and required placeholders")
    check(PromptKind.allCases.count == 5, "liveCards is the fourth of five prompt kinds")
    check(PromptKind.liveCards.requiredPlaceholders
          == [PromptTemplate.cardsPlaceholder, PromptTemplate.newTextPlaceholder],
          "it requires both placeholders")
    check(PromptPreferences.missingPlaceholders(in: "no placeholders here", for: .liveCards)
          == [PromptTemplate.cardsPlaceholder, PromptTemplate.newTextPlaceholder],
          "and both are reported missing when absent")

    let suite = UserDefaults(suiteName: "RMTests-\(UUID().uuidString)")!
    PromptPreferences.set("MY CARDS PROMPT", for: .liveCards, in: suite)
    check(PromptPreferences.template(for: .liveCards, in: suite) == "MY CARDS PROMPT",
          "saving the cards prompt stores it")
    check(PromptPreferences.template(for: .rollingNotes, in: suite)
          == PromptPreferences.defaultTemplate(for: .rollingNotes),
          "and leaves the rolling-notes prompt's own key untouched")
  }

  do {
    section("CardsPrompt.contextText lists visible cards, capped, or says none yet")
    check(CardsPrompt.contextText(for: CardDeck()) == "(none yet)", "an empty deck says so")

    let cards = (1...25).map { i in
      cardsTestCard("card-\(String(format: "%02d", i))-xxxxxxxx", .action, "Item \(i)", first: i, last: i)
    }
    let deck = CardDeck(cards: cards, pass: 25)
    let text = CardsPrompt.contextText(for: deck)
    let lines = text.split(separator: "\n")
    check(lines.count == CardsPrompt.contextLimit, "the context is capped at \(CardsPrompt.contextLimit)")
    let firstCard = deck.visible.first!
    check(lines.first?.contains(firstCard.shortID) == true, "each line carries the card's short id")
    check(lines.first?.contains("ACTION") == true, "and the kind, uppercased")
  }

  do {
    section("CardsPrompt.render substitutes both the cards context and the new text")
    let deck = CardDeck(cards: [cardsTestCard("only-card-id", .question, "Any blockers?")], pass: 1)
    let rendered = CardsPrompt.render(
      template: PromptTemplate.defaultCardsTemplate, deck: deck, newText: "[OTHERS] some new text")
    check(!rendered.contains(PromptTemplate.cardsPlaceholder), "the cards placeholder is gone")
    check(!rendered.contains(PromptTemplate.newTextPlaceholder), "so is the new-text placeholder")
    check(rendered.contains("[OTHERS] some new text"), "the new text is in the rendered prompt")
    check(rendered.contains("QUESTION"), "the existing card's context line is in the rendered prompt")
  }
}
