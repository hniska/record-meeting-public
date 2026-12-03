import Foundation

/// Parses and rewrites `[SPEAKER_X] HH:MM:SS  text` diarized transcripts.
enum TranscriptParser {
  private static let pattern = #"^\[([^\]]+)\]\s+(\d{2}:\d{2}:\d{2})\s+(.*)$"#

  static func parse(text: String) -> [Utterance] {
    let regex = try? NSRegularExpression(pattern: pattern)
    return text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
      let s = String(line)
      let range = NSRange(s.startIndex..., in: s)
      guard let regex, let m = regex.firstMatch(in: s, range: range),
            let lr = Range(m.range(at: 1), in: s),
            let tr = Range(m.range(at: 2), in: s),
            let txr = Range(m.range(at: 3), in: s)
      else { return nil }
      return Utterance(
        speakerLabel: String(s[lr]),
        timestamp: String(s[tr]),
        text: String(s[txr])
      )
    }
  }

  /// Rewrites only LEADING `[label]` markers — never substrings inside utterance text.
  /// Atomic via temp file + rename(2).
  static func renameSpeaker(in url: URL, from oldLabel: String, to newLabel: String) throws {
    let original = try String(contentsOf: url, encoding: .utf8)
    let regex = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])

    let lines = original.split(separator: "\n", omittingEmptySubsequences: false)
    let rewritten: [String] = lines.map { rawLine in
      let line = String(rawLine)
      let range = NSRange(line.startIndex..., in: line)
      guard let m = regex.firstMatch(in: line, range: range),
            let lr = Range(m.range(at: 1), in: line)
      else { return line }
      if String(line[lr]) != oldLabel { return line }
      var out = line
      out.replaceSubrange(lr, with: newLabel)
      return out
    }
    var joined = rewritten.joined(separator: "\n")
    if !original.hasSuffix("\n") {
      // preserve absence of trailing newline
    } else if !joined.hasSuffix("\n") {
      joined.append("\n")
    }

    let tmp = url.appendingPathExtension("tmp-\(UUID().uuidString)")
    try joined.write(to: tmp, atomically: false, encoding: .utf8)
    do {
      _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    } catch {
      try? FileManager.default.removeItem(at: tmp)
      throw error
    }
  }
}
