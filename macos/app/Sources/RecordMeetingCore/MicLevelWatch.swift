import Foundation

/// Tells if the microphone records speech too quietly.
///
/// On 24 Nov 2026 two room meetings were recorded with the voice at about
/// -45 dBFS, 20 dB under the usual level, because the macOS input volume was
/// 47 %. The file grew and the channel carried sound, so `MicStallWatch` and
/// `ChannelSilenceWatch` saw nothing wrong, and nothing told the user.
///
/// The level of a window is the 90th percentile of its seconds: the loud
/// seconds, when somebody talks. The average is no use, because it includes
/// every pause. A window counts only when it has talk in it: its loud seconds
/// are at least `speechSpreadDB` over its quiet ones. Without that rule, a
/// quiet room with nobody talking reads as low at any input volume.
///
/// The limits come from 30 recordings of the user: normal meetings had their
/// voice at -16 to -26 dB, the quiet ones at -41 to -45 dB. A long hold keeps
/// one far-away speaker from starting the warning.
public struct MicLevelWatch {
  private let limitDB: Float
  private let speechSpreadDB: Float
  private let windowSeconds: Int
  private let holdSeconds: Int
  private let clearMarginDB: Float

  /// The last `windowSeconds` levels in dBFS, oldest first.
  private var window: [Float] = []
  /// Seconds in a row with talk under the limit.
  private var lowSeconds = 0

  /// True while speech stays too quiet. A plain value; the caller decides what
  /// to show.
  public private(set) var isLow = false

  /// The level of the loud seconds in the last full window with talk in it,
  /// in dBFS. For the log. Nil before the first such window.
  public private(set) var voiceLevelDB: Float?

  /// The loud (90th percentile) and quiet (10th percentile) level of the last
  /// full window, with or without talk, in dBFS. For the log: it answers "was
  /// the sound low" after the meeting. Nil before the first full window.
  public private(set) var windowLevels: (loud: Float, quiet: Float)?

  public init(
    limitDB: Float = -40,
    speechSpreadDB: Float = 12,
    windowSeconds: Int = 60,
    holdSeconds: Int = 120,
    clearMarginDB: Float = 3
  ) {
    self.limitDB = limitDB
    self.speechSpreadDB = speechSpreadDB
    self.windowSeconds = max(2, windowSeconds)
    self.holdSeconds = max(1, holdSeconds)
    self.clearMarginDB = clearMarginDB
  }

  public mutating func reset() {
    window.removeAll(keepingCapacity: true)
    lowSeconds = 0
    isLow = false
    voiceLevelDB = nil
    windowLevels = nil
  }

  /// Call once a second while the recording runs, with the RMS of the newest
  /// microphone chunk. Do not call during a pause.
  public mutating func observe(micRMS: Float) {
    // -120 dB stands for digital silence, so a zero sample is not -infinity.
    let db = micRMS > 0 ? 20 * log10(micRMS) : -120
    window.append(max(db, -120))
    if window.count > windowSeconds { window.removeFirst(window.count - windowSeconds) }
    guard window.count == windowSeconds else { return }

    let sorted = window.sorted()
    let loud = Self.percentile(sorted, 0.9)
    let quiet = Self.percentile(sorted, 0.1)
    windowLevels = (loud, quiet)
    // No talk in the window: no verdict either way.
    guard loud - quiet >= speechSpreadDB else { return }

    voiceLevelDB = loud
    if loud < limitDB {
      lowSeconds += 1
      if lowSeconds >= holdSeconds { isLow = true }
    } else {
      lowSeconds = 0
      if loud >= limitDB + clearMarginDB { isLow = false }
    }
  }

  /// Linear interpolation between the closest ranks, on sorted values.
  private static func percentile(_ sorted: [Float], _ q: Float) -> Float {
    let position = q * Float(sorted.count - 1)
    let below = Int(position.rounded(.down))
    let above = min(below + 1, sorted.count - 1)
    let fraction = position - Float(below)
    return sorted[below] + (sorted[above] - sorted[below]) * fraction
  }
}

/// What the user can do about a low microphone level.
public enum MicVolumeFix: Equatable, Sendable {
  /// Software can set the input volume, and it is under the target.
  case raise(to: Float)
  /// Software cannot set the input volume. The Sound settings show the input
  /// level and let the user choose another microphone.
  case openSoundSettings
}

public enum InputVolumeAdvice {
  /// The input volume the Raise button sets.
  public static let target: Float = 0.8

  /// Nil when there is nothing to do: the volume is already at the target or
  /// higher, so the cause is the distance to the microphone, and a warning
  /// would only make the user think that the recording does not work.
  public static func fix(volume: Float?, settable: Bool) -> MicVolumeFix? {
    guard settable, let volume else { return .openSoundSettings }
    return volume < target ? .raise(to: target) : nil
  }
}
