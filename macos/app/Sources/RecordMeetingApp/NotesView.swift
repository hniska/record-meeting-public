import RecordMeetingCore
import SwiftUI

/// Renders the meeting notes Claude Code wrote.
///
/// `NotesMarkdown` supplies the block structure; inline markup (`**bold**`,
/// `` `code` ``, links) is handed to `AttributedString(markdown:)` here. The
/// split keeps the parser small and still gives the reader rich text.
struct NotesView: View {
  let blocks: [NotesBlock]
  /// Seek the transcript's audio. nil when there is no audio beside the file,
  /// which hides the seek buttons rather than showing dead ones.
  let onSeek: ((Double) -> Void)?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          row(for: block)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
      .textSelection(.enabled)
    }
  }

  @ViewBuilder
  private func row(for block: NotesBlock) -> some View {
    switch block {
    case .heading(let level, let text):
      Text(text)
        .font(headingFont(level))
        .padding(.top, level <= 2 ? 8 : 2)
        .frame(maxWidth: .infinity, alignment: .leading)

    case .bullet(let indent, let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(indent == 0 ? "•" : "◦")
          .foregroundColor(.secondary)
        inline(text)
        seekButton(for: text)
      }
      .padding(.leading, CGFloat(indent) * 16)
      .frame(maxWidth: .infinity, alignment: .leading)

    case .paragraph(let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        inline(text)
        seekButton(for: text)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

    case .table(let header, let rows):
      // Wide tables scroll on their own rather than stretching the window.
      ScrollView(.horizontal, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 0) {
          tableRow(header, isHeader: true)
          Divider()
          ForEach(Array(rows.enumerated()), id: \.offset) { _, cells in
            tableRow(cells, isHeader: false)
            Divider().opacity(0.4)
          }
        }
        .padding(.vertical, 4)
      }
    }
  }

  private func tableRow(_ cells: [String], isHeader: Bool) -> some View {
    HStack(alignment: .top, spacing: 0) {
      ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
        inline(cell)
          .font(isHeader ? .callout.weight(.semibold) : .callout)
          .frame(width: 180, alignment: .leading)
          .padding(.vertical, 4)
          .padding(.trailing, 8)
      }
    }
  }

  private func headingFont(_ level: Int) -> Font {
    switch level {
    case 1: return .title2.weight(.bold)
    case 2: return .headline
    default: return .subheadline.weight(.semibold)
    }
  }

  private func inline(_ text: String) -> Text {
    // `.inlineOnlyPreservingWhitespace` so a stray `#` or `-` in the text is
    // not re-interpreted as block syntax we already handled.
    if let attributed = try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    {
      return Text(attributed)
    }
    return Text(text)
  }

  /// Notes often quote a timestamp. When they do, offer to play from there.
  @ViewBuilder
  private func seekButton(for text: String) -> some View {
    if let onSeek, let seconds = NotesView.firstTimestamp(in: text) {
      Button {
        onSeek(seconds)
      } label: {
        Image(systemName: "play.circle")
          .foregroundColor(.accentColor)
          .font(.caption)
      }
      .buttonStyle(.plain)
      .help("Play the recording from this point")
    }
  }

  /// The first `HH:MM:SS` in the text, as seconds. Reuses `Timestamp` so the
  /// notes and the transcript agree on what a timestamp looks like.
  static func firstTimestamp(in text: String) -> Double? {
    let pattern = #"\b\d{1,2}:\d{2}:\d{2}\b"#
    guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
    return Timestamp.seconds(from: String(text[range]))
  }
}
