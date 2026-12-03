import Foundation

/// A problem with the capture that the floating panel must show.
public enum CaptureWarning: Equatable, Sendable {
  /// The microphone stopped and the file does not grow.
  case microphoneLost
  /// The microphone had sound and then had none for a long time.
  case microphoneSilent
  /// The microphone records speech too quietly, and the user can fix it:
  /// raise the input volume (`canRaise`) or open the Sound settings.
  case microphoneLow(canRaise: Bool)
  /// System audio had sound and then had none for a long time, while another
  /// app was playing audio.
  case systemAudioSilent
  /// The microphone has had no sound since the recording started.
  case microphoneNeverHeard
  /// System audio has had no sound since the recording started, while another
  /// app was playing audio.
  case systemAudioNeverHeard

  public var message: String {
    switch self {
    case .microphoneLost:
      return "The microphone stopped. Audio is not being saved. Stop and start the recording."
    case .microphoneSilent:
      return "No sound from the microphone for 1 minute or more."
    case .systemAudioSilent:
      return
        "Another app is playing audio, but the recording has had no sound from it for 5 minutes."
    case .microphoneNeverHeard:
      return "No sound from the microphone since the recording started."
    case .microphoneLow:
      return "The microphone level is low."
    case .systemAudioNeverHeard:
      return "Another app is playing audio, but the recording gets no sound from it."
    }
  }

  /// True when audio is being lost. Silence can be normal, so a silent channel
  /// is only information.
  public var isSerious: Bool { self == .microphoneLost }

  /// The System Settings page that can solve this warning. A channel that had
  /// no sound from the start can be a missing permission. A channel that had
  /// sound and lost it cannot, so the other warnings have no page.
  public var permissionSettingsURL: URL? {
    let page: String
    switch self {
    case .microphoneNeverHeard: page = "Privacy_Microphone"
    case .systemAudioNeverHeard: page = "Privacy_ScreenCapture"
    case .microphoneLost, .microphoneSilent, .microphoneLow, .systemAudioSilent: return nil
    }
    return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")
  }
}

extension CaptureWarning {
  /// The input page of the Sound settings.
  public static let soundInputSettingsURL = URL(
    string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!
}

/// Decides which capture warning the floating panel shows.
///
/// The panel must show this because a notification is not dependable: macOS
/// can hide notifications during Focus and during screen sharing, and those
/// are the times when meetings occur.
///
/// A channel that goes silent is not a fault, so it shows only after a long
/// time. The microphone limit is short, because the silence level is far below
/// room tone: a real microphone does not reach it. System audio is digital
/// silence each time nobody talks, so its limit is longer.
///
/// `ChannelSilenceWatch` reports transitions only, and both channels start as
/// silent, so a channel with no sound from the start sends no event. This
/// struct counts that case itself. Nobody may have played any sound yet, so
/// the result is a quiet line and not an alarm.
///
/// Silent system audio is correct when no other app plays audio: a meeting
/// with all people in the room has no system audio at all. So the system clocks
/// count only the seconds when another app has its audio output running. A
/// warning that showed in a room-only meeting made the user think that the
/// recording did not work, and restart the app.
public struct CaptureHealth {
  private let micSilenceTicks: Int
  private let systemSilenceTicks: Int
  private let micNeverHeardTicks: Int
  private let systemNeverHeardTicks: Int

  /// The file position when the microphone was lost. Nil when it is not lost.
  private var lostAtFrames: Int64?
  /// Ticks of silence for each channel. Nil when the channel is not silent.
  private var micQuietTicks: Int?
  private var systemQuietTicks: Int?
  /// Ticks since the start with no sound yet. Nil after the first sound, and
  /// it stays nil until `reset`.
  private var micUnheardTicks: Int? = 0
  private var systemUnheardTicks: Int? = 0
  /// What the user can do about a low microphone level. Nil when the level
  /// is fine, or when nothing can be done.
  private var micLevelFix: MicVolumeFix?

  /// One tick is one call to `observe`. The caller makes one call a second.
  public init(
    micSilenceTicks: Int = 60,
    systemSilenceTicks: Int = 300,
    micNeverHeardTicks: Int = 60,
    systemNeverHeardTicks: Int = 120
  ) {
    self.micSilenceTicks = max(1, micSilenceTicks)
    self.systemSilenceTicks = max(1, systemSilenceTicks)
    self.micNeverHeardTicks = max(1, micNeverHeardTicks)
    self.systemNeverHeardTicks = max(1, systemNeverHeardTicks)
  }

  /// The most serious warning, or nil.
  public var warning: CaptureWarning? {
    if lostAtFrames != nil { return .microphoneLost }
    if let ticks = micQuietTicks, ticks >= micSilenceTicks { return .microphoneSilent }
    if let ticks = micUnheardTicks, ticks >= micNeverHeardTicks { return .microphoneNeverHeard }
    // Before system audio: the user can fix this one at once, with one click.
    if let fix = micLevelFix { return .microphoneLow(canRaise: fix != .openSoundSettings) }
    if let ticks = systemQuietTicks, ticks >= systemSilenceTicks { return .systemAudioSilent }
    if let ticks = systemUnheardTicks, ticks >= systemNeverHeardTicks {
      return .systemAudioNeverHeard
    }
    return nil
  }

  public mutating func reset() {
    lostAtFrames = nil
    micQuietTicks = nil
    systemQuietTicks = nil
    micUnheardTicks = 0
    systemUnheardTicks = 0
    micLevelFix = nil
  }

  /// From `MicLevelWatch` and `InputVolumeAdvice`: nil when the level is fine
  /// or when nothing can be done about it.
  public mutating func setMicrophoneLevel(fix: MicVolumeFix?) {
    micLevelFix = fix
  }

  public mutating func microphoneLost(framesWritten: Int64) {
    lostAtFrames = framesWritten
  }

  /// Call once a second while the recording runs. Do not call during a pause:
  /// a pause must not count as silence. `otherAppPlaying` is true when an app
  /// other than this one has its audio output running.
  public mutating func observe(
    events: [ChannelAudioEvent], framesWritten: Int64, otherAppPlaying: Bool
  ) {
    if let lost = lostAtFrames, lost != framesWritten { lostAtFrames = nil }
    // Count first, so the tick that reports the silence starts at zero.
    if let ticks = micQuietTicks { micQuietTicks = ticks + 1 }
    if let ticks = micUnheardTicks { micUnheardTicks = ticks + 1 }
    if otherAppPlaying {
      if let ticks = systemQuietTicks { systemQuietTicks = ticks + 1 }
      if let ticks = systemUnheardTicks { systemUnheardTicks = ticks + 1 }
    }
    for event in events {
      switch event {
      case .micWentSilent: micQuietTicks = 0
      case .micReturned:
        micQuietTicks = nil
        micUnheardTicks = nil
      case .systemWentSilent: systemQuietTicks = 0
      case .systemReturned:
        systemQuietTicks = nil
        systemUnheardTicks = nil
      }
    }
  }
}
