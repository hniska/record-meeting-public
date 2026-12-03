import Foundation
import RecordMeetingCore

/// `ChannelSilenceWatch` reports transitions only, and both channels start
/// silent. So a channel with no sound from the start of the recording gave no
/// event and no warning for the whole meeting.
func runCaptureNeverHeardTests() {
  let micNever = "No sound from the microphone since the recording started."
  let systemNever = "Another app is playing audio, but the recording gets no sound from it."
  let micSilent = "No sound from the microphone for 1 minute or more."
  let systemSilent =
    "Another app is playing audio, but the recording has had no sound from it for 5 minutes."

  func tick(_ health: inout CaptureHealth, _ count: Int, otherAppPlaying: Bool = true) {
    for _ in 0..<count {
      health.observe(events: [], framesWritten: 0, otherAppPlaying: otherAppPlaying)
    }
  }

  do {
    section("CaptureHealth: system audio that is silent from the start")
    var health = CaptureHealth()
    health.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: true)
    tick(&health, 118)
    check(health.warning == nil, "under the limit there is no line")
    tick(&health, 1)
    check(health.warning?.message == systemNever, "at 120 ticks the line shows")
    health.observe(events: [.systemReturned], framesWritten: 0, otherAppPlaying: true)
    check(health.warning == nil, "the first sound clears it")
    tick(&health, 400)
    check(health.warning == nil, "and it does not come back later in the recording")
  }

  do {
    section("CaptureHealth: a microphone that is silent from the start")
    var health = CaptureHealth()
    health.observe(events: [.systemReturned], framesWritten: 0, otherAppPlaying: true)
    tick(&health, 58)
    check(health.warning == nil, "under the limit there is no line")
    tick(&health, 1)
    check(health.warning?.message == micNever, "at 60 ticks the line shows")
    health.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: true)
    check(health.warning == nil, "the first sound clears it")
    tick(&health, 400)
    check(health.warning == nil, "and it does not come back later in the recording")
  }

  do {
    section("CaptureHealth: a pause does not count")
    var health = CaptureHealth()
    tick(&health, 59)
    // During a pause `Recorder` does not call `observe`, for any length of time.
    check(health.warning == nil, "59 ticks before the pause are under the limit")
    tick(&health, 1)
    check(health.warning?.message == micNever, "one tick after the pause reaches the limit")
  }

  do {
    section("CaptureHealth: reset starts the clock again")
    var health = CaptureHealth()
    tick(&health, 200)
    check(health.warning?.message == micNever, "the warning shows before the reset")
    health.reset()
    check(health.warning == nil, "reset clears it")
    tick(&health, 59)
    check(health.warning == nil, "the clock started again from zero")
    tick(&health, 1)
    check(health.warning?.message == micNever, "and reaches the limit again")

    health.reset()
    health.observe(events: [.micReturned, .systemReturned], framesWritten: 0, otherAppPlaying: true)
    health.reset()
    tick(&health, 60)
    check(health.warning?.message == micNever, "sound in the last recording does not count")
  }

  do {
    section("CaptureHealth: the order of the never-heard warnings")
    var both = CaptureHealth()
    tick(&both, 130)
    check(both.warning?.message == micNever, "the microphone comes before system audio")
    both.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: true)
    check(both.warning?.message == systemNever, "system audio shows when the microphone has sound")

    var lost = CaptureHealth()
    tick(&lost, 130)
    lost.microphoneLost(framesWritten: 0)
    check(lost.warning == .microphoneLost, "a lost microphone comes first")

    var micQuiet = CaptureHealth()
    micQuiet.observe(events: [.micWentSilent], framesWritten: 0, otherAppPlaying: true)
    tick(&micQuiet, 60)
    check(micQuiet.warning?.message == micSilent, "a silent microphone comes before never heard")

    var systemQuiet = CaptureHealth()
    systemQuiet.observe(events: [.systemWentSilent, .micReturned], framesWritten: 0, otherAppPlaying: true)
    tick(&systemQuiet, 300)
    check(systemQuiet.warning?.message == systemSilent, "silent system audio comes before never heard")

    var micFirst = CaptureHealth()
    micFirst.observe(events: [.systemReturned, .systemWentSilent], framesWritten: 0, otherAppPlaying: true)
    tick(&micFirst, 300)
    check(micFirst.warning?.message == micNever, "never-heard microphone comes before silent system audio")
  }

  do {
    // A meeting with everyone in the room: no app plays audio, so system
    // audio is silent and that is correct. The warning used to show after
    // 2 minutes anyway, and the user restarted the app because of it.
    section("CaptureHealth: no system audio warning when no other app plays audio")
    var room = CaptureHealth()
    room.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: false)
    tick(&room, 600, otherAppPlaying: false)
    check(room.warning == nil, "a room-only meeting gets no never-heard line")

    var ding = CaptureHealth()
    ding.observe(
      events: [.micReturned, .systemReturned, .systemWentSilent], framesWritten: 0,
      otherAppPlaying: false)
    tick(&ding, 900, otherAppPlaying: false)
    check(ding.warning == nil, "one notification sound and then silence gets no line")

    var call = CaptureHealth()
    call.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: false)
    tick(&call, 300, otherAppPlaying: false)
    tick(&call, 119)
    check(call.warning == nil, "only the time while another app plays counts")
    tick(&call, 1)
    check(call.warning?.message == systemNever, "120 s of audio from an app that never arrives")

    var gaps = CaptureHealth()
    gaps.observe(events: [.micReturned], framesWritten: 0, otherAppPlaying: true)
    tick(&gaps, 59)
    tick(&gaps, 100, otherAppPlaying: false)
    tick(&gaps, 59)
    check(gaps.warning == nil, "the playing time adds up over gaps")
    tick(&gaps, 1)
    check(gaps.warning?.message == systemNever, "and reaches the limit")

    var lostTap = CaptureHealth()
    lostTap.observe(
      events: [.micReturned, .systemReturned, .systemWentSilent], framesWritten: 0,
      otherAppPlaying: true)
    tick(&lostTap, 200, otherAppPlaying: false)
    tick(&lostTap, 299)
    check(lostTap.warning == nil, "a silence counts only while another app plays")
    tick(&lostTap, 1)
    check(lostTap.warning?.message == systemSilent, "5 minutes of playing time with no sound")
  }

  do {
    section("CaptureWarning: never heard is a note with a page to check")
    let base = "x-apple.systempreferences:com.apple.preference.security?"
    check(!CaptureWarning.microphoneNeverHeard.isSerious, "no sound yet can be normal")
    check(!CaptureWarning.systemAudioNeverHeard.isSerious, "no sound yet can be normal")
    check(
      CaptureWarning.microphoneNeverHeard.permissionSettingsURL?.absoluteString
        == base + "Privacy_Microphone",
      "the microphone warning opens the microphone page")
    check(
      CaptureWarning.systemAudioNeverHeard.permissionSettingsURL?.absoluteString
        == base + "Privacy_ScreenCapture",
      "the system audio warning opens the screen and system audio page")
    for warning in [CaptureWarning.microphoneLost, .microphoneSilent, .systemAudioSilent] {
      check(warning.permissionSettingsURL == nil, "a channel that had sound has no permission page")
    }
    for warning in [CaptureWarning.microphoneNeverHeard, .systemAudioNeverHeard] {
      check(!warning.message.contains("\u{2014}"), "the text has no em dash")
    }
  }
}
