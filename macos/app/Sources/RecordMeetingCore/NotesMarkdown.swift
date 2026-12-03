import Foundation

/// One piece of rendered meeting notes.
///
/// Block structure only. Inline markup (`**bold**`, `` `code` ``, links) is
/// left in the text for the view to render with `AttributedString(markdown:)`,
/// so this stays small and the view still gets rich text.
public enum NotesBlock: Equatable, Sendable {
  case heading(level: Int, text: String)
  case bullet(indent: Int, text: String)
  case table(header: [String], rows: [[String]])
  case paragraph(String)
}

/// Reads the Markdown that Claude Code returns into blocks the UI can lay out.
///
/// Deliberately not a general Markdown engine: the shipped prompt asks for a
/// known skeleton. But the prompt is user-editable, so anything unrecognised
/// falls through to `.paragraph` rather than being dropped. Losing the user's
/// notes because they reworded a prompt would be the worse failure.
public enum NotesMarkdown {
  public static func blocks(from markdown: String) -> [NotesBlock] {
    var blocks: [NotesBlock] = []
    var paragraph: [String] = []
    let lines = markdown.components(separatedBy: .newlines)
    var index = 0

    func flushParagraph() {
      guard !paragraph.isEmpty else { return }
      blocks.append(.paragraph(paragraph.joined(separator: " ")))
      paragraph.removeAll()
    }

    while index < lines.count {
      let raw = lines[index]
      let line = raw.trimmingCharacters(in: .whitespaces)

      if line.isEmpty {
        flushParagraph()
        index += 1
        continue
      }

      if let heading = heading(from: line) {
        flushParagraph()
        blocks.append(heading)
        index += 1
        continue
      }

      // A table needs a separator row under its header, which is what tells
      // it apart from prose that merely contains a pipe.
      if line.contains("|"), index + 1 < lines.count,
        isSeparatorRow(lines[index + 1].trimmingCharacters(in: .whitespaces))
      {
        flushParagraph()
        let header = cells(of: line)
        var rows: [[String]] = []
        index += 2
        while index < lines.count {
          let candidate = lines[index].trimmingCharacters(in: .whitespaces)
          guard candidate.contains("|"), !candidate.isEmpty else { break }
          rows.append(cells(of: candidate))
          index += 1
        }
        blocks.append(.table(header: header, rows: rows))
        continue
      }

      if let bullet = bullet(from: raw) {
        flushParagraph()
        blocks.append(bullet)
        index += 1
        continue
      }

      paragraph.append(line)
      index += 1
    }

    flushParagraph()
    return blocks
  }

  // MARK: - Line shapes

  private static func heading(from line: String) -> NotesBlock? {
    guard line.hasPrefix("#") else { return nil }
    let hashes = line.prefix { $0 == "#" }
    let level = hashes.count
    guard level <= 6 else { return nil }
    let text = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    return .heading(level: level, text: text)
  }

  private static func bullet(from raw: String) -> NotesBlock? {
    let leading = raw.prefix { $0 == " " || $0 == "\t" }
    // A tab is worth one level, and two spaces are one level, which is what
    // both the shipped prompt and every model we have seen produce.
    let width = leading.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
    let line = raw.trimmingCharacters(in: .whitespaces)

    var text: String?
    for marker in ["* ", "- ", "+ "] where line.hasPrefix(marker) {
      text = String(line.dropFirst(marker.count))
      break
    }
    if text == nil, let dot = line.firstIndex(of: "."),
      line[line.startIndex..<dot].allSatisfy(\.isNumber),
      line.index(after: dot) < line.endIndex,
      line[line.index(after: dot)] == " "
    {
      text = String(line[line.index(dot, offsetBy: 2)...])
    }

    guard let text else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    return .bullet(indent: width / 2, text: trimmed)
  }

  /// `| --- | :--- |` and friends: only pipes, dashes, colons and spaces,
  /// with at least one dash so a row of empty cells is not mistaken for one.
  private static func isSeparatorRow(_ line: String) -> Bool {
    guard line.contains("-"), line.contains("|") else { return false }
    return line.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
  }

  private static func cells(of line: String) -> [String] {
    var body = line
    if body.hasPrefix("|") { body.removeFirst() }
    if body.hasSuffix("|") { body.removeLast() }
    return body.components(separatedBy: "|").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
  }
}
