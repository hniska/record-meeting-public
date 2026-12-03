import Foundation

/// Where in the draft a quoted span was found.
public struct EvidenceHit: Equatable, Sendable {
  /// Media clock of the segment holding the first matched word.
  public let startSeconds: Double
  /// Indexes into the `EvidenceIndex` segments the span covers.
  public let firstSegment: Int
  public let lastSegment: Int
  /// Share of the span's words that were found, 1 for a verbatim match.
  public let ratio: Double
}

/// The draft window an extraction turn saw, prepared for looking spans up.
///
/// Built once per turn from whole segments, so every hit maps back to a
/// segment and therefore to a time in the recording.
public struct EvidenceIndex: Sendable {
  public let segments: [LiveSegment]
  let tokens: [String]
  /// Segment index of each token.
  let owner: [Int]

  public init(segments: [LiveSegment]) {
    self.segments = segments
    var tokens: [String] = []
    var owner: [Int] = []
    for (i, segment) in segments.enumerated() {
      for token in Evidence.tokens(segment.text) {
        tokens.append(token)
        owner.append(i)
      }
    }
    self.tokens = tokens
    self.owner = owner
  }
}

/// "Evidence or it did not happen": the merge drops any item whose quoted
/// span is not in the window it came from. This is the matching rule.
///
/// The draft has a high word error rate, and the model is asked to copy the
/// span verbatim, so the rule sits between the two: a verbatim match after
/// normalisation wins outright; failing that, the span's words must appear
/// in order with at most a fifth of them missing or misheard.
public enum Evidence {
  /// Share of a span's words that must be found, in order, for a hit.
  public static let minimumRatio = 0.8
  /// A shorter span is too easy to hit by chance in a meeting about the
  /// same subject.
  public static let minimumTokens = 3
  /// Extra draft words a span may straddle: misheard words often come out as
  /// two, or as one word glued to its neighbour.
  static let slack = 2

  /// Lowercased words of three letters or more, letters and digits only. Short
  /// words are the ones the draft mishears most and they carry no evidence.
  public static func tokens(_ text: String) -> [String] {
    text.lowercased()
      .split { !($0.isLetter || $0.isNumber) }
      .map(String.init)
      .filter { $0.count >= 3 }
  }

  /// Looks a quoted span up in the window. Nil when it is not there.
  public static func locate(span: String, in index: EvidenceIndex) -> EvidenceHit? {
    let needle = tokens(span)
    guard needle.count >= minimumTokens, !index.tokens.isEmpty else { return nil }
    let hay = index.tokens

    var best: (ratio: Double, first: Int, last: Int)?
    for start in hay.indices {
      // Greedy in-order match inside a window a little longer than the span.
      let end = min(hay.count, start + needle.count + slack)
      var matched = 0
      var firstHit: Int?
      var lastHit = start
      var position = start
      for word in needle {
        guard position < end else { break }
        if let found = hay[position..<end].firstIndex(of: word) {
          matched += 1
          if firstHit == nil { firstHit = found }
          lastHit = found
          position = found + 1
        }
      }
      guard let firstHit else { continue }
      let ratio = Double(matched) / Double(needle.count)
      if ratio >= minimumRatio, ratio > (best?.ratio ?? 0) {
        best = (ratio, firstHit, lastHit)
        if ratio == 1 { break }
      }
    }
    guard let best else { return nil }
    let first = index.owner[best.first]
    return EvidenceHit(
      startSeconds: index.segments[first].startSeconds,
      firstSegment: first,
      lastSegment: index.owner[best.last],
      ratio: best.ratio)
  }
}
