import RecordMeetingCore
import SwiftUI

/// One card as shown in the panel feed, the reader window and the transcript
/// viewer. Three call sites, one row so the three never drift apart.
struct CardRow: View {
  let card: Card
  /// False under a heading that already names the kind.
  let showsKind: Bool
  /// Plays the recording from the card's evidence; nil where there is no
  /// player (e.g. the live reader window, which has no seek).
  let onSeek: ((Double) -> Void)?

  init(card: Card, showsKind: Bool = true, onSeek: ((Double) -> Void)? = nil) {
    self.card = card
    self.showsKind = showsKind
    self.onSeek = onSeek
  }

  var body: some View {
    let symbol = Self.symbol(for: card.kind)
    HStack(alignment: .top, spacing: 8) {
      // A fixed column, so the text starts at one position for each kind.
      Image(systemName: symbol.name)
        .foregroundColor(symbol.color)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          if showsKind {
            Text(card.kind.title.uppercased())
              .font(.caption2.weight(.semibold))
              .foregroundColor(symbol.color)
          }
          if let startSeconds = card.startSeconds {
            let timestamp = Timestamp.string(from: startSeconds)
            if let onSeek {
              Button {
                onSeek(startSeconds)
              } label: {
                Text(timestamp)
                  .font(.system(.caption2, design: .monospaced))
                  .foregroundColor(.secondary)
              }
              .buttonStyle(.plain)
              .help("Play the recording from this point")
            } else {
              Text(timestamp)
                .font(.system(.caption2, design: .monospaced))
                .foregroundColor(.secondary)
            }
          }
        }
        Text(card.text)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        if card.owner != nil || card.due != nil {
          Text([card.owner, card.due].compactMap { $0 }.joined(separator: " · "))
            .font(.caption)
            .foregroundColor(.secondary)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  static func symbol(for kind: CardKind) -> (name: String, color: Color) {
    switch kind {
    case .blocker: return ("exclamationmark.octagon.fill", .red)
    case .risk: return ("exclamationmark.triangle.fill", .orange)
    case .decision: return ("checkmark.seal.fill", .green)
    case .action: return ("arrow.right.circle.fill", .blue)
    case .question: return ("questionmark.circle", .secondary)
    }
  }
}
