import Foundation
import RecordMeetingCore

/// On 24 Nov 2026 two room meetings were recorded with the voice at about
/// -45 dBFS, 20 dB under the usual -24 dB. The macOS input volume was 47 %.
/// Nothing told the user during the meeting.
func runMicLevelTests() {
  /// RMS for a level in dBFS.
  func rms(_ db: Float) -> Float { pow(10, db / 20) }

  /// One second of talk: loud seconds at `voice`, the pauses 20 dB lower.
  /// 3 loud seconds in every 10, like a conversation.
  func talk(_ watch: inout MicLevelWatch, seconds: Int, voice: Float, from start: Int = 0) {
    for i in start..<(start + seconds) {
      watch.observe(micRMS: rms(i % 10 < 3 ? voice : voice - 20))
    }
  }

  do {
    section("MicLevelWatch: quiet speech is low after the hold time")
    var watch = MicLevelWatch()
    talk(&watch, seconds: 60 + 118, voice: -45)
    check(!watch.isLow, "under 60 s of window plus 120 s of hold there is no verdict")
    talk(&watch, seconds: 2, voice: -45, from: 178)
    check(watch.isLow, "today's level is low")
    if let level = watch.voiceLevelDB {
      check(abs(level - -45) < 1, "the voice level is the level of the loud seconds")
    } else {
      check(false, "the voice level is known")
    }
  }

  do {
    section("MicLevelWatch: normal speech is never low")
    var watch = MicLevelWatch()
    talk(&watch, seconds: 3600, voice: -24)
    check(!watch.isLow, "an hour at the usual level")
  }

  do {
    section("MicLevelWatch: a quiet room with nobody talking is not low")
    var watch = MicLevelWatch()
    // Room tone only, at a normal input volume: steady, and far under -40 dB.
    for i in 0..<3600 { watch.observe(micRMS: rms(i % 2 == 0 ? -55 : -57)) }
    check(!watch.isLow, "no talk means no verdict")
    // The log shows the levels of every full window, also without talk, so a
    // report like "the sound was low" can be answered from the log.
    if let levels = watch.windowLevels {
      check(abs(levels.loud - -55) < 1 && abs(levels.quiet - -57) < 1, "the window levels")
    } else {
      check(false, "a full window has levels, also without talk")
    }
    watch.reset()
    check(watch.windowLevels == nil, "reset forgets them")
  }

  do {
    section("MicLevelWatch: a short quiet part is not low")
    var watch = MicLevelWatch()
    talk(&watch, seconds: 300, voice: -24)
    // A person far from the microphone talks for 90 s.
    talk(&watch, seconds: 90, voice: -45, from: 300)
    talk(&watch, seconds: 300, voice: -24, from: 390)
    check(!watch.isLow, "90 s of a quiet speaker is under the hold time")
  }

  do {
    section("MicLevelWatch: louder speech clears it, with a margin")
    var watch = MicLevelWatch()
    talk(&watch, seconds: 300, voice: -45)
    check(watch.isLow, "low first")
    talk(&watch, seconds: 120, voice: -39, from: 300)
    check(watch.isLow, "just over the limit is inside the margin, so it stays")
    talk(&watch, seconds: 120, voice: -30, from: 420)
    check(!watch.isLow, "clearly louder speech clears it")
  }

  do {
    section("MicLevelWatch: reset starts again")
    var watch = MicLevelWatch()
    talk(&watch, seconds: 300, voice: -45)
    check(watch.isLow, "low first")
    watch.reset()
    check(!watch.isLow, "reset clears it")
    check(watch.voiceLevelDB == nil, "and forgets the window")
    talk(&watch, seconds: 170, voice: -45)
    check(!watch.isLow, "the window and the hold start from zero")
  }

  do {
    section("MicLevelWatch: digital silence is not a level")
    var watch = MicLevelWatch()
    for _ in 0..<600 { watch.observe(micRMS: 0) }
    check(!watch.isLow, "zero samples give no verdict and no crash")
  }

  do {
    section("InputVolumeAdvice: show the warning only when it can be fixed")
    check(
      InputVolumeAdvice.fix(volume: 0.47, settable: true) == .raise(to: 0.8),
      "47 % can be raised to 80 %")
    check(
      InputVolumeAdvice.fix(volume: 0.8, settable: true) == nil,
      "at 80 % a raise does not help, so nothing shows")
    check(InputVolumeAdvice.fix(volume: 1.0, settable: true) == nil, "nor at 100 %")
    check(
      InputVolumeAdvice.fix(volume: nil, settable: false) == .openSoundSettings,
      "a microphone without a volume control gets the Sound settings")
    check(
      InputVolumeAdvice.fix(volume: 0.3, settable: false) == .openSoundSettings,
      "a volume that software cannot set gets the Sound settings")
  }

  do {
    section("CaptureHealth: the low microphone warning")
    let message = "The microphone level is low."
    var health = CaptureHealth()
    health.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: false)
    check(health.warning == nil, "nothing to show yet")
    health.setMicrophoneLevel(fix: .raise(to: 0.8))
    check(health.warning == .microphoneLow(canRaise: true), "a volume that can be raised")
    check(health.warning?.message == message, "the text")
    check(health.warning?.isSerious == false, "a quiet line, not an alarm")
    check(health.warning?.permissionSettingsURL == nil, "no permission page")
    health.setMicrophoneLevel(fix: .openSoundSettings)
    check(health.warning == .microphoneLow(canRaise: false), "a volume that cannot be set")
    health.setMicrophoneLevel(fix: nil)
    check(health.warning == nil, "it clears")

    health.setMicrophoneLevel(fix: .raise(to: 0.8))
    health.reset()
    check(health.warning == nil, "reset forgets it")

    var order = CaptureHealth()
    order.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: true)
    for _ in 0..<130 { order.observe(events: [], framesWritten: 0, otherAppPlaying: true) }
    check(order.warning == .systemAudioNeverHeard, "system audio first")
    order.setMicrophoneLevel(fix: .raise(to: 0.8))
    check(
      order.warning == .microphoneLow(canRaise: true),
      "a low microphone comes before system audio: the user can fix it at once")
    order.microphoneLost(framesWritten: 0)
    check(order.warning == .microphoneLost, "a lost microphone comes first")
    check(!message.contains("\u{2014}"), "the text has no em dash")
  }

  do {
    section("CaptureWarning: the Sound settings page")
    check(
      CaptureWarning.soundInputSettingsURL.absoluteString.hasPrefix(
        "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
      "the input page of the Sound settings")
  }
}
