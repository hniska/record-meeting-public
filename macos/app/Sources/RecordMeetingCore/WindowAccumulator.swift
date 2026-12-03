import Foundation

/// Collects the draft text the engine emits.
///
/// `SlidingWindowAsrManager` emits one update per processed window, not a
/// revision of a single current utterance, and it can re-emit a window it
/// has already sent. So updates are keyed by window start: a repeat replaces
/// the earlier text for that window instead of appending a duplicate.
///
/// `finish()` returns a final string that can hold audio no completed window
/// covered — everything after the last window boundary. A meeting shorter
/// than one window produces no updates at all, only that tail. `promoteTail`
/// keeps it, minus whatever the windows already said, so a short recording
/// still yields a file.
///
/// In practice the engine does not return only that last part: it returns
/// the whole transcript, decoded a second time. `promoteTail` therefore has
/// to find where the windows end inside it, and to refuse a tail it cannot
/// place.
public struct WindowAccumulator {
  private var windows: [Double: LiveSegment] = [:]
  private var tails: [LiveSegment] = []

  public init() {}

  /// Records the text for one window. A repeat for the same start replaces it.
  public mutating func upsert(
    windowStart: Double, text: String, isConfirmed: Bool, speaker: LiveSpeaker
  ) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      windows.removeValue(forKey: windowStart)
      return
    }
    windows[windowStart] = LiveSegment(
      speaker: speaker, startSeconds: windowStart, text: trimmed, isConfirmed: isConfirmed)
  }

  /// The most a tail may add. The tail covers the audio after the last
  /// window: one window plus its context, thus a few seconds of speech. A
  /// longer addition means the tail restates speech the windows already
  /// carry, and adding it would write the meeting a second time.
  private static let maxTailLetters = 500

  /// Adds the part of a closing string the windows do not already contain.
  ///
  /// The comparison runs over letters, not whole words, because the engine
  /// cuts its windows in the middle of a word: the same speech arrives as
  /// "kapital" + "stocken" from two windows and as "kapitalstocken" from the
  /// tail. Compared word by word those are two different sequences, so a tail
  /// that restated a whole meeting was appended to it a second time.
  public mutating func promoteTail(_ text: String, at seconds: Double, speaker: LiveSpeaker) {
    let tail = KeyStream(words(in: text))
    guard !tail.isEmpty else { return }
    let known = KeyStream(words(in: ordered().map(\.text).joined(separator: " ")))

    // No window completed, so the tail is the whole recording and all there
    // is. This is the short meeting the type comment describes.
    if known.isEmpty {
      append(tail.remainder(after: 0), at: seconds, speaker: speaker)
      return
    }

    // Already said in full, anywhere in what we have.
    if known.contains(tail) { return }

    // Drop the leading letters the windows already carry: either because the
    // tail continues from their end, or because it starts at the beginning
    // of the recording and runs through them.
    let covered = max(known.overlap(with: tail), tail.position(after: known))
    guard tail.letterCount - covered <= Self.maxTailLetters else { return }
    append(tail.remainder(after: covered), at: seconds, speaker: speaker)
  }

  private mutating func append(_ text: String, at seconds: Double, speaker: LiveSpeaker) {
    guard !text.isEmpty else { return }
    tails.append(
      LiveSegment(speaker: speaker, startSeconds: seconds, text: text, isConfirmed: true))
  }

  /// Every segment, windows and tails together, in recording order.
  public func ordered() -> [LiveSegment] {
    (Array(windows.values) + tails).sorted { a, b in
      a.startSeconds == b.startSeconds
        ? a.speaker.rawValue < b.speaker.rawValue : a.startSeconds < b.startSeconds
    }
  }

  public var transcript: LiveTranscript { LiveTranscript(segments: ordered()) }

  // MARK: - Word comparison
  //
  // Comparison ignores case and punctuation, because the engine punctuates a
  // re-emitted window differently from the first time it saw it.

  private struct Word {
    let original: String
    let key: String
  }

  private func words(in text: String) -> [Word] {
    text.split(whereSeparator: \.isWhitespace).compactMap { raw in
      let key = raw.lowercased().unicodeScalars
        .filter { CharacterSet.alphanumerics.contains($0) }
        .reduce(into: "") { $0.unicodeScalars.append($1) }
      guard !key.isEmpty else { return nil }
      return Word(original: String(raw), key: key)
    }
  }

  /// Words laid out as one run of letters, keeping the place of each word in
  /// it. Comparing the run rather than the words makes a window seam that
  /// splits a word invisible to the comparison, which is the whole point.
  private struct KeyStream {
    private let letters: [Character]
    private let words: [Word]
    /// Where each word starts in `letters`.
    private let starts: [Int]

    init(_ words: [Word]) {
      var letters: [Character] = []
      var starts: [Int] = []
      for word in words {
        starts.append(letters.count)
        letters.append(contentsOf: word.key)
      }
      self.letters = letters
      self.words = words
      self.starts = starts
    }

    var isEmpty: Bool { letters.isEmpty }
    var letterCount: Int { letters.count }

    /// Whether `other` appears anywhere in this run.
    func contains(_ other: KeyStream) -> Bool {
      let needle = other.letters
      guard !needle.isEmpty, letters.count >= needle.count else { return false }
      for start in 0...(letters.count - needle.count)
      where Array(letters[start..<(start + needle.count)]) == needle {
        return true
      }
      return false
    }

    /// How many letters at the start of `other` repeat the end of this run.
    func overlap(with other: KeyStream) -> Int {
      for k in stride(from: min(letters.count, other.letters.count), through: 1, by: -1)
      where letters.suffix(k) == other.letters.prefix(k) {
        return k
      }
      return 0
    }

    /// Where `known` ends inside this run, or 0 when it cannot be found.
    ///
    /// The engine decodes the audio again for its closing string, so the two
    /// runs are close but seldom equal: one word in the middle comes back
    /// different and the whole-run comparison fails. Looking for the *end* of
    /// `known` inside this run finds the seam even so. A long anchor is tried
    /// first, because a short one can match by chance; the rightmost match
    /// wins, so a chance match earlier cannot cut the tail short.
    func position(after known: KeyStream) -> Int {
      for length in [64, 32, 16, 8] where known.letters.count >= length {
        let anchor = Array(known.letters.suffix(length))
        if let end = lastOccurrence(of: anchor) { return end }
      }
      return 0
    }

    /// The index just past the last occurrence of `needle`, or nil.
    private func lastOccurrence(of needle: [Character]) -> Int? {
      guard !needle.isEmpty, letters.count >= needle.count else { return nil }
      for start in stride(from: letters.count - needle.count, through: 0, by: -1)
      where letters[start..<(start + needle.count)].elementsEqual(needle) {
        return start + needle.count
      }
      return nil
    }

    /// The original words the first `covered` letters do not already account
    /// for. A word the overlap only partly covers is kept whole: repeating a
    /// few letters reads better in a draft than losing the rest of a word.
    func remainder(after covered: Int) -> String {
      guard
        let first = words.indices.first(where: {
          starts[$0] + words[$0].key.count > covered
        })
      else { return "" }
      return words[first...].map(\.original).joined(separator: " ")
    }
  }
}
