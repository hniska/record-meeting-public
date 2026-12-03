import Foundation

/// What the caller should do about the microphone this second.
public enum MicStallVerdict: Equatable {
  /// Nothing to do: audio is arriving, or the recording is paused or stopped.
  case keepGoing
  /// No audio for long enough that the capture graph must be rebuilt.
  case restartMic
  /// The rebuilds did not help. Tell the user, before a whole meeting is lost.
  case warnUser
}

/// Notices when the microphone stops feeding the mixer.
///
/// The mic clock is the master clock: `AudioMixer` writes one output chunk per
/// mic chunk, so a mic that stops delivering buffers freezes the audio file
/// while the elapsed time on screen, which runs off the wall clock, keeps
/// counting. That is how a five-minute meeting became a seven-second file when
/// a Bluetooth headset connected: `.AVAudioEngineConfigurationChange` fired,
/// the tap was reinstalled without error, and no buffer ever arrived again.
///
/// This is the decision part, kept away from AVAudioEngine so it can be
/// tested: the caller reports how many frames the mixer has written, once a
/// second, and this says whether that number has been standing still long
/// enough to act on.
///
/// Recovery is tried a few times before the user is bothered, because a
/// rebuild usually works, and it is reported only once per stall so a
/// microphone that is truly gone does not produce a banner every three
/// seconds. Frames arriving again clears everything, including the attempt
/// budget, so a second stall later in the same meeting is treated on its own.
public struct MicStallWatch {
  /// Ticks without a single new frame before the microphone counts as stalled.
  private let stallTicks: Int
  /// How many rebuilds to try before giving up and warning the user.
  private let maxRestarts: Int

  /// Frames written at the previous observation. `nil` until the first one.
  private var lastFrames: Int64?
  private var quietTicks = 0
  private var restartsUsed = 0
  private var didWarn = false

  /// - Parameters:
  ///   - stallTicks: observations without progress before acting. The caller
  ///     observes once a second, so the default is three seconds — long enough
  ///     that a busy machine hiccuping between two tap callbacks is not
  ///     mistaken for a dead microphone.
  ///   - maxRestarts: rebuild attempts per stall before warning the user.
  public init(stallTicks: Int = 3, maxRestarts: Int = 2) {
    self.stallTicks = max(1, stallTicks)
    self.maxRestarts = max(0, maxRestarts)
  }

  /// Forget everything. Call when a recording starts or stops.
  public mutating func reset() {
    lastFrames = nil
    quietTicks = 0
    restartsUsed = 0
    didWarn = false
  }

  /// Report where the audio file stands. Call once a second while recording.
  ///
  /// A pause writes no frames on purpose, so it is not a stall: the counter is
  /// cleared instead, and resuming starts the count from zero.
  public mutating func observe(
    framesWritten: Int64,
    isRunning: Bool,
    isPaused: Bool
  ) -> MicStallVerdict {
    guard isRunning, !isPaused else {
      lastFrames = isRunning ? framesWritten : nil
      quietTicks = 0
      return .keepGoing
    }

    guard let previous = lastFrames else {
      lastFrames = framesWritten
      return .keepGoing
    }

    if framesWritten != previous {
      // Audio is flowing. Any rebuild we asked for did its job, so give the
      // next stall — a different device, a different cause — a full budget.
      lastFrames = framesWritten
      quietTicks = 0
      restartsUsed = 0
      didWarn = false
      return .keepGoing
    }

    quietTicks += 1
    guard quietTicks >= stallTicks else { return .keepGoing }
    // Start the clock again either way, so a rebuild is given the same three
    // seconds to prove itself that the original stall took to detect.
    quietTicks = 0

    if restartsUsed < maxRestarts {
      restartsUsed += 1
      return .restartMic
    }
    guard !didWarn else { return .keepGoing }
    didWarn = true
    return .warnUser
  }
}
