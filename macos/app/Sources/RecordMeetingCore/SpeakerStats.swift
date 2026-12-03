import Foundation

/// One utterance as AssemblyAI returned it, times in milliseconds from the
/// start of the audio. Stored in `.utterances.json` beside the transcript.
/// `end` is optional so a response without it still decodes.
public struct TimedUtterance: Codable, Equatable {
  public var speaker: String
  public var start: Int
  public var end: Int?
  public var text: String

  public init(speaker: String, start: Int, end: Int?, text: String) {
    self.speaker = speaker
    self.start = start
    self.end = end
    self.text = text
  }
}

/// How much one speaker talked.
public struct SpeakerTalkTime: Equatable, Identifiable {
  public let label: String
  public let seconds: Double
  /// Fraction of all talk time, 0...1.
  public let share: Double
  /// Runs of consecutive utterances by this speaker.
  public let turns: Int

  public var id: String { label }
}

/// Talk time per speaker, from exact timing (`compute`) or, for an old
/// transcript with start times only, an estimate (`estimate`).
public enum SpeakerStats {
  public static func compute(_ utterances: [TimedUtterance]) -> [SpeakerTalkTime] {
    rows(utterances.map { u in
      let duration = u.end.map { max(0, Double($0 - u.start) / 1000) } ?? 0
      return (u.speaker, duration)
    })
  }

  /// Each line lasts until the next line starts, so pauses count as speech.
  /// The last line has no end and counts as 0.
  public static func estimate(starts: [(label: String, startSeconds: Double)]) -> [SpeakerTalkTime] {
    rows(starts.enumerated().map { i, line in
      let next = i + 1 < starts.count ? starts[i + 1].startSeconds : line.startSeconds
      return (line.label, max(0, next - line.startSeconds))
    })
  }

  /// Takes speaker names from the transcript lines, matched by index,
  /// because a rename rewrites `.diarized.txt` and never the timing file.
  /// When the counts differ the join is not safe, so the raw labels are
  /// written the way the transcript first wrote them (`SPEAKER_A`).
  public static func relabel(_ utterances: [TimedUtterance], with labels: [String]) -> [TimedUtterance] {
    let matches = labels.count == utterances.count
    return utterances.enumerated().map { i, u in
      var copy = u
      copy.speaker = matches ? labels[i] : "SPEAKER_\(u.speaker)"
      return copy
    }
  }

  private static func rows(_ spans: [(label: String, seconds: Double)]) -> [SpeakerTalkTime] {
    var seconds: [String: Double] = [:]
    var turns: [String: Int] = [:]
    var order: [String] = []
    var previous: String?
    for span in spans {
      if seconds[span.label] == nil { order.append(span.label) }
      seconds[span.label, default: 0] += span.seconds
      if span.label != previous { turns[span.label, default: 0] += 1 }
      previous = span.label
    }
    let total = seconds.values.reduce(0, +)
    return order
      .map { label in
        SpeakerTalkTime(
          label: label,
          seconds: seconds[label]!,
          share: total > 0 ? seconds[label]! / total : 0,
          turns: turns[label] ?? 0)
      }
      // Stable: equal talk time keeps first-appearance order.
      .enumerated()
      .sorted { $0.element.seconds != $1.element.seconds ? $0.element.seconds > $1.element.seconds : $0.offset < $1.offset }
      .map(\.element)
  }
}
