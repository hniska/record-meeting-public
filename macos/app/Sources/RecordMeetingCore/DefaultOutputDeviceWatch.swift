import Foundation

/// Decides when the system audio tap has to be rebuilt.
///
/// The Core Audio process tap is created with no device UID, which means "the
/// system default output device", resolved once when the tap is created. It
/// does not follow the default device afterwards, so connecting a Bluetooth
/// headset in the middle of a meeting would leave the tap bound to the device
/// nobody is listening to, and the system half of the recording would go
/// silent. The only fix is to tear the tap down and build a new one.
///
/// The device is not the whole story. A Bluetooth headset is two Core Audio
/// devices — an A2DP output at 44.1 kHz and an HFP output at 16 kHz — and
/// macOS switches between the two profiles on the *same* device id when
/// something opens the headset microphone. The default output device never
/// moves, so watching the device alone sees nothing, while the tap goes on
/// reading a stream that no longer exists and the system half of the recording
/// is silent for the rest of the meeting. The nominal sample rate is what
/// gives that away, so it is part of what the tap is bound to.
///
/// This is the decision part, kept away from Core Audio so it can be tested:
/// the caller reports which device the system now prefers and at what rate,
/// and this says whether that is worth a rebuild. Device id 0 is
/// `kAudioObjectUnknown` and is treated the same as "could not read it".
public struct DefaultOutputDeviceWatch {
  /// The device the running tap was built against. `nil` until the first
  /// observation, and whenever the current device cannot be read.
  public private(set) var boundDeviceID: UInt32?
  /// The nominal sample rate that device had when the tap was built. `nil`
  /// when it was never readable, which simply means the rate is not compared.
  public private(set) var boundSampleRate: Double?

  /// Rates this far apart are the same rate. Core Audio reports them as
  /// doubles, and no real profile switch is a fraction of a hertz.
  private static let rateTolerance = 1.0

  public init() {}

  /// Records the device, and optionally the rate, a freshly built tap belongs
  /// to. An unreadable rate leaves the remembered one alone: it is a failed
  /// reading, not a change.
  public mutating func bind(to deviceID: UInt32?, sampleRate: Double? = nil) {
    boundDeviceID = (deviceID == 0) ? nil : deviceID
    if let sampleRate, sampleRate > 0 {
      boundSampleRate = sampleRate
    }
  }

  /// True when the tap must be rebuilt, and then also rebinds, so the repeat
  /// notifications Core Audio sends for one change are quiet.
  ///
  /// It stays quiet in four cases: no recording is running, the default device
  /// could not be read, the rate could not be read (tearing down a working tap
  /// on a bad reading would lose audio for nothing), and nothing moved.
  public mutating func shouldRebuild(
    observed: UInt32?,
    sampleRate: Double? = nil,
    isCapturing: Bool
  ) -> Bool {
    guard isCapturing else { return false }
    guard let observed, observed != 0 else { return false }
    guard let bound = boundDeviceID else {
      bind(to: observed, sampleRate: sampleRate)
      return false
    }
    guard observed == bound else {
      // A different device brings its own rate; that is one change, not two.
      bind(to: observed, sampleRate: sampleRate)
      return true
    }
    // Same device: the profile may still have changed underneath it.
    guard let sampleRate, sampleRate > 0 else { return false }
    guard let boundRate = boundSampleRate else {
      bind(to: observed, sampleRate: sampleRate)
      return false
    }
    guard abs(sampleRate - boundRate) > Self.rateTolerance else { return false }
    bind(to: observed, sampleRate: sampleRate)
    return true
  }
}
