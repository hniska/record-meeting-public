import Foundation

/// Decides whether a span of audio was you or the far end, by comparing how
/// loud the two capture channels were across that span.
///
/// This is routing, not diarization. The microphone also hears the
/// loudspeaker, so remote speech leaks into the mic channel. Echo is far
/// quieter than direct speech, so a ratio with a margin handles the normal
/// case, but the labels stay a good guess.
///
/// When neither channel wins by `ratio`, the previous decision is held for
/// `hangoverSeconds` rather than flipped, so one quiet word in the middle of
/// a sentence does not change speaker.
public struct SpeakerAttributor {
  public let ratio: Double
  public let floor: Float
  public let hangoverSeconds: Double

  private struct Sample {
    let start: Double
    let end: Double
    let mic: Float
    let system: Float
  }

  private var samples: [Sample] = []
  private var lastLabel: LiveSpeaker = .others
  private var lastDecisionEnd: Double = -.greatestFiniteMagnitude

  public init(ratio: Double = 2.0, floor: Float = 0.005, hangoverSeconds: Double = 1.0) {
    self.ratio = ratio
    self.floor = floor
    self.hangoverSeconds = hangoverSeconds
  }

  /// Records the loudness of both channels over one span of the recording.
  public mutating func record(micRMS: Float, systemRMS: Float, from: Double, to: Double) {
    guard to > from else { return }
    samples.append(Sample(start: from, end: to, mic: micRMS, system: systemRMS))
  }

  /// The speaker for a word's time span.
  public mutating func label(from: Double, to: Double) -> LiveSpeaker {
    var mic = 0.0
    var system = 0.0
    for s in samples where s.end > from && s.start < to {
      let overlap = min(s.end, to) - max(s.start, from)
      guard overlap > 0 else { continue }
      mic += Double(s.mic) * overlap
      system += Double(s.system) * overlap
    }

    guard mic + system > Double(floor) else { return held(at: from) }

    let decided: LiveSpeaker
    if mic > system * ratio {
      decided = .you
    } else if system > mic * ratio {
      decided = .others
    } else {
      return held(at: from)
    }

    lastLabel = decided
    lastDecisionEnd = to
    return decided
  }

  /// Discards samples that end before `seconds`, so a long meeting does not
  /// keep every level reading in memory.
  public mutating func forget(before seconds: Double) {
    samples.removeAll { $0.end < seconds }
  }

  private func held(at seconds: Double) -> LiveSpeaker {
    seconds - lastDecisionEnd <= hangoverSeconds ? lastLabel : .others
  }
}
