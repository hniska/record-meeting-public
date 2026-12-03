import Foundation

/// A channel of the mix starting or stopping to carry sound.
public enum ChannelAudioEvent: Equatable {
  case micWentSilent
  case micReturned
  case systemWentSilent
  case systemReturned
}

/// Watches the two halves of the mix separately and reports when one of them
/// stops carrying sound.
///
/// `MicStallWatch` answers "is the audio file still growing". This answers the
/// question after it: the file grows, the duration matches the wall clock, and
/// the recording is still useless because one of the two sources went quiet.
/// A Bluetooth headset does exactly this — the device keeps delivering buffers
/// after its profile changes underneath, so nothing looks broken, but the level
/// drops by some forty decibels and the meeting is gone.
///
/// Levels are compared as RMS, not peak. A collapsed channel keeps a little
/// bus noise, so its peak stays well above zero while its RMS falls off a
/// cliff; in the recording this was written for, peak told the two states apart
/// by 0 dB and RMS by 44 dB.
///
/// Silence is not a fault by itself — nobody talks for the whole meeting — so
/// this only reports transitions, and only after the silence has lasted. The
/// caller decides what a report is worth: a line in the log, or a warning.
public struct ChannelSilenceWatch {
  /// Below this RMS a channel counts as carrying nothing. About -70 dBFS,
  /// which sits far under room tone and far over a collapsed channel.
  private let silenceRMS: Float
  /// Observations of silence before a channel is called dead.
  private let silenceTicks: Int

  private var micState = ChannelState()
  private var systemState = ChannelState()

  /// Per-channel bookkeeping. Both channels start silent, so a channel that
  /// never carries anything produces no event at all — there was no transition
  /// to report, and the caller learns that from the absence of a `returned`.
  private struct ChannelState {
    var isAudible = false
    var quietTicks = 0
  }

  public init(silenceRMS: Float = 0.000_316, silenceTicks: Int = 3) {
    self.silenceRMS = silenceRMS
    self.silenceTicks = max(1, silenceTicks)
  }

  public mutating func reset() {
    micState = ChannelState()
    systemState = ChannelState()
  }

  /// Report the loudness of both channels. Call once a second while recording.
  /// Returns the transitions worth writing down, microphone first.
  public mutating func observe(micRMS: Float, systemRMS: Float) -> [ChannelAudioEvent] {
    var events = [ChannelAudioEvent]()
    if let mic = step(&micState, rms: micRMS) {
      events.append(mic ? .micReturned : .micWentSilent)
    }
    if let system = step(&systemState, rms: systemRMS) {
      events.append(system ? .systemReturned : .systemWentSilent)
    }
    return events
  }

  /// Advances one channel. Returns `true` when it just became audible,
  /// `false` when it just went silent, and `nil` when nothing changed.
  private func step(_ state: inout ChannelState, rms: Float) -> Bool? {
    if rms >= silenceRMS {
      state.quietTicks = 0
      guard !state.isAudible else { return nil }
      state.isAudible = true
      return true
    }
    guard state.isAudible else { return nil }
    state.quietTicks += 1
    guard state.quietTicks >= silenceTicks else { return nil }
    state.isAudible = false
    state.quietTicks = 0
    return false
  }
}
