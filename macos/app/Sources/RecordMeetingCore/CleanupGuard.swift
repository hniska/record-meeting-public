import Foundation

/// Decides whether a model's rewrite of one draft line is safe to show, or
/// whether the raw line must be kept instead. Loose on purpose (see
/// CLAUDE.md): it bans invented words and invented numbers, and little else.
/// It does not, and cannot, guarantee that a name survives - deletions are
/// unrestricted up to half the line - that is the loose setting working as
/// chosen. The raw text stays one click away for exactly that reason.
public enum CleanupGuard {
  /// A cleaned line is accepted only if raw and cleaned can be aligned in
  /// order under `unitsMatch`, with no more than half the raw tokens deleted
  /// and no invented number. Returns the cleaned line, or nil meaning "keep
  /// the raw".
  public static func accept(raw: String, cleaned: String) -> String? {
    guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !cleaned.contains("\n")
    else { return nil }

    // A run of digits in the cleaned line must come from the same run in the
    // raw line, read left to right and compared as exact strings. This is
    // simpler than, and independent of, the token alignment below: it is
    // what catches `123` -> `23` and a number repeated that was said once.
    guard isSubsequence(digitRuns(cleaned), of: digitRuns(raw)) else { return nil }

    let rawTokens = tokenize(raw)
    let cleanedTokens = tokenize(cleaned)
    guard let deletions = minimumDeletions(rawTokens: rawTokens, cleanedTokens: cleanedTokens)
    else { return nil }
    // Inclusive: exactly half deleted still passes. `appstore` -> `App Store`
    // is 0 deletions under this counting (one raw token merges into a
    // 1:2 pairing, it is not dropped), which is the point of counting units
    // rather than a length ratio.
    guard deletions * 2 <= rawTokens.count else { return nil }

    return cleaned
  }

  // MARK: - Tokenising

  /// Lowercased, split on everything that is not a letter or a digit.
  private static func tokenize(_ text: String) -> [String] {
    text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
  }

  /// Maximal runs of digit characters, in order, as they appear in `text`.
  private static func digitRuns(_ text: String) -> [String] {
    var runs: [String] = []
    var current = ""
    for ch in text {
      if ch.isNumber {
        current.append(ch)
      } else if !current.isEmpty {
        runs.append(current)
        current = ""
      }
    }
    if !current.isEmpty { runs.append(current) }
    return runs
  }

  /// Whether `needle` appears in `haystack`, in order, comparing elements
  /// exactly - not whether one *contains* the other as a substring, which is
  /// what would let `23` slip past as part of `123`.
  private static func isSubsequence(_ needle: [String], of haystack: [String]) -> Bool {
    var searchFrom = haystack.startIndex
    for want in needle {
      guard let found = haystack[searchFrom...].firstIndex(of: want) else { return false }
      searchFrom = haystack.index(after: found)
    }
    return true
  }

  // MARK: - Alignment

  /// The fewest raw tokens that must be dropped for some in-order alignment
  /// of `rawTokens` and `cleanedTokens` to exist, or nil if no alignment
  /// exists at all (a cleaned token nothing can pair with - an insertion).
  ///
  /// A DP over (i, j): from a state having consumed `i` raw and `j` cleaned
  /// tokens, either drop the next 1-3 raw tokens (a deletion, `j` unchanged),
  /// or pair the next 1-3 raw tokens with the next 1-3 cleaned tokens (their
  /// concatenations must be equal, or - for a 1:1 pair only - a near
  /// substitution per `unitsMatch`). A cleaned token can only ever be
  /// consumed by a pairing, so nothing here can leave one unmatched.
  ///
  /// Every transition strictly increases `i`, so a single forward pass over
  /// `i` (any order of `j` within it) already has every dependency resolved:
  /// nothing at a given `i` is ever built from another state at the same `i`.
  private static func minimumDeletions(rawTokens: [String], cleanedTokens: [String]) -> Int? {
    let r = rawTokens.count
    let c = cleanedTokens.count
    var dp = Array(repeating: Array(repeating: Int?.none, count: c + 1), count: r + 1)
    dp[0][0] = 0

    for i in 0...r {
      for j in 0...c {
        guard let cost = dp[i][j] else { continue }

        if i < r {
          for k in 1...min(3, r - i) {
            let candidate = cost + k
            if dp[i + k][j] == nil || dp[i + k][j]! > candidate {
              dp[i + k][j] = candidate
            }
          }
        }

        guard i < r, j < c else { continue }
        for k1 in 1...min(3, r - i) {
          let rawUnit = rawTokens[i..<(i + k1)].joined()
          for k2 in 1...min(3, c - j) {
            let cleanedUnit = cleanedTokens[j..<(j + k2)].joined()
            // Near-substitution only between two single tokens. Allowing it
            // on a merged 2-3 token window as well lets an unrelated word
            // hide behind a long shared prefix - "problem med tieto" would
            // fuzzily match "problem med information" as one 3:3 unit, the
            // shared "problemmed" swamping the one word that actually
            // differs. A merge/split (k1 != 1 or k2 != 1) must be exact.
            let matches =
              k1 == 1 && k2 == 1 ? unitsMatch(rawUnit, cleanedUnit) : rawUnit == cleanedUnit
            guard matches else { continue }
            if dp[i + k1][j + k2] == nil || dp[i + k1][j + k2]! > cost {
              dp[i + k1][j + k2] = cost
            }
          }
        }
      }
    }
    return dp[r][c]
  }

  /// Equal, or a near substitution: same first character, both at least 3
  /// characters, Levenshtein distance at most half the longer length
  /// (floor, inclusive). Below 3 characters only an exact match counts - a
  /// one- or two-character token is too easy to "correct" into anything.
  private static func unitsMatch(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    guard let fa = a.first, let fb = b.first, fa == fb else { return false }
    guard a.count >= 3, b.count >= 3 else { return false }
    let longer = max(a.count, b.count)
    return levenshtein(a, b) <= longer / 2
  }

  private static func levenshtein(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var previousRow = Array(0...b.count)
    for i in 1...a.count {
      var row = [i] + Array(repeating: 0, count: b.count)
      for j in 1...b.count {
        row[j] =
          a[i - 1] == b[j - 1]
          ? previousRow[j - 1]
          : 1 + min(previousRow[j - 1], previousRow[j], row[j - 1])
      }
      previousRow = row
    }
    return previousRow[b.count]
  }
}
