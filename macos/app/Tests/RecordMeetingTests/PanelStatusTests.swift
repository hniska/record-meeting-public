import Combine
import Foundation
import RecordMeetingCore

/// The decisions behind the floating panel: what it warns about while a
/// recording runs, and what it says after Stop.
@MainActor
func runPanelStatusTests() {
  do {
    section("CaptureHealth: a lost microphone shows until audio moves again")
    var health = CaptureHealth()
    check(health.warning == nil, "a new recording has no warning")
    health.microphoneLost(framesWritten: 1000)
    check(health.warning == .microphoneLost, "the loss is shown")
    health.observe(events: [], framesWritten: 1000, otherAppPlaying: true)
    check(health.warning == .microphoneLost, "it stays while the file does not grow")
    health.observe(events: [], framesWritten: 1480, otherAppPlaying: true)
    check(health.warning == nil, "it clears when the file grows again")
  }

  do {
    section("CaptureHealth: a silent channel is shown only after a long time")
    var health = CaptureHealth(micSilenceTicks: 3, systemSilenceTicks: 5)
    health.observe(events: [.micWentSilent], framesWritten: 10, otherAppPlaying: true)
    check(health.warning == nil, "a short silence is normal")
    health.observe(events: [], framesWritten: 20, otherAppPlaying: true)
    health.observe(events: [], framesWritten: 30, otherAppPlaying: true)
    check(health.warning == nil, "still under the limit")
    health.observe(events: [], framesWritten: 40, otherAppPlaying: true)
    check(health.warning == .microphoneSilent, "a long silence is shown")
    health.observe(events: [.micReturned], framesWritten: 50, otherAppPlaying: true)
    check(health.warning == nil, "sound coming back clears it")
  }

  do {
    section("CaptureHealth: the system channel waits longer, and the worst warning wins")
    var health = CaptureHealth(micSilenceTicks: 2, systemSilenceTicks: 4)
    health.observe(events: [.systemWentSilent], framesWritten: 10, otherAppPlaying: true)
    for frames in [20, 30, 40] as [Int64] { health.observe(events: [], framesWritten: frames, otherAppPlaying: true) }
    check(health.warning == nil, "system audio is under its own limit")
    health.observe(events: [], framesWritten: 50, otherAppPlaying: true)
    check(health.warning == .systemAudioSilent, "system audio is shown at its limit")
    health.observe(events: [.micWentSilent], framesWritten: 60, otherAppPlaying: true)
    health.observe(events: [], framesWritten: 70, otherAppPlaying: true)
    health.observe(events: [], framesWritten: 80, otherAppPlaying: true)
    check(health.warning == .microphoneSilent, "a silent microphone comes before silent system audio")
    health.microphoneLost(framesWritten: 80)
    check(health.warning == .microphoneLost, "a lost microphone comes first")
    health.reset()
    check(health.warning == nil, "reset forgets everything")
    health.observe(events: [], framesWritten: 90, otherAppPlaying: true)
    check(health.warning == nil, "and no silence clock is still running")
  }

  do {
    section("CaptureWarning: only a lost microphone is serious")
    check(CaptureWarning.microphoneLost.isSerious, "the file is not growing")
    check(!CaptureWarning.microphoneSilent.isSerious, "silence can be normal")
    check(!CaptureWarning.systemAudioSilent.isSerious, "silence can be normal")
    for warning in [CaptureWarning.microphoneLost, .microphoneSilent, .systemAudioSilent] {
      check(!warning.message.isEmpty, "each warning has text")
      check(!warning.message.contains("\u{2014}"), "the text has no em dash")
    }
  }

  do {
    section("RecordingMeters: the warning has the life of one recording")
    let meters = RecordingMeters()
    var publishes = 0
    let token = meters.$captureWarning.dropFirst().sink { _ in publishes += 1 }
    meters.start()
    let afterStart = publishes
    meters.setCaptureWarning(.microphoneLost)
    meters.setCaptureWarning(.microphoneLost)
    check(meters.captureWarning == .microphoneLost, "the warning is held")
    check(publishes == afterStart + 1, "an unchanged warning does not publish")
    meters.pause()
    check(meters.captureWarning == .microphoneLost, "a pause does not hide a warning")
    meters.stop()
    check(meters.captureWarning == nil, "stop clears it")
    meters.setCaptureWarning(.microphoneSilent)
    meters.start()
    check(meters.captureWarning == nil, "start clears it")
    token.cancel()
  }

  let first = URL(fileURLWithPath: "/tmp/meeting_a.m4a")
  let later = URL(fileURLWithPath: "/tmp/meeting_b.m4a")

  do {
    section("SavedMeetingProgress: says Audio saved only after the file is safe")
    var progress = SavedMeetingProgress(meeting: first)
    check(progress.phase == .saving, "it starts as saving")
    check(!progress.isFinal, "saving is not an end")
    progress.apply(.transcriptionStarted, for: first)
    check(progress.phase == .saving, "nothing moves it past saving except the saved file")
    progress.apply(.transcriptReady, for: first)
    check(progress.phase == .saving, "not even a transcript")
    progress.apply(.audioSaved(expectsTranscript: true), for: first)
    check(progress.phase == .audioSaved, "the saved file moves it on")
    check(!progress.isFinal, "a transcript is still to come")
    check(progress.autoCloseDelay == nil, "so it does not close by itself")
  }

  do {
    section("SavedMeetingProgress: the normal way to a transcript")
    var progress = SavedMeetingProgress(meeting: first)
    progress.apply(.audioSaved(expectsTranscript: true), for: first)
    progress.apply(.transcriptionStarted, for: first)
    check(progress.phase == .transcribing, "transcribing")
    check(!progress.isFinal, "work is still running")
    progress.apply(.transcriptReady, for: first)
    check(progress.phase == .transcriptReady, "ready")
    check(progress.isFinal, "ready is an end")
    check(progress.autoCloseDelay != nil, "so it closes by itself")
    progress.apply(.audioSaved(expectsTranscript: true), for: first)
    check(progress.phase == .transcriptReady, "a late event cannot move it back")
  }

  do {
    section("SavedMeetingProgress: the ways that end without a transcript")
    var off = SavedMeetingProgress(meeting: first)
    off.apply(.audioSaved(expectsTranscript: false), for: first)
    check(off.phase == .audioSaved && off.isFinal, "transcription off ends at Audio saved")

    var cancelled = SavedMeetingProgress(meeting: first)
    cancelled.apply(.audioSaved(expectsTranscript: true), for: first)
    cancelled.apply(.transcriptionStarted, for: first)
    cancelled.apply(.transcriptionCancelled, for: first)
    check(cancelled.phase == .audioSaved && cancelled.isFinal, "a cancel ends at Audio saved")

    var failed = SavedMeetingProgress(meeting: first)
    failed.apply(.audioSaved(expectsTranscript: true), for: first)
    failed.apply(.problem, for: first)
    check(failed.phase == .needsAttention && failed.isFinal, "a problem before the start needs attention")
    check(failed.phase.title.hasPrefix("Audio saved"), "and still says the audio is safe")

    var delay = SavedMeetingProgress(meeting: first)
    delay.apply(.audioSaved(expectsTranscript: true), for: first)
    delay.apply(.problem, for: first)
    var ready = SavedMeetingProgress(meeting: first)
    ready.apply(.audioSaved(expectsTranscript: true), for: first)
    ready.apply(.transcriptionStarted, for: first)
    ready.apply(.transcriptReady, for: first)
    check((delay.autoCloseDelay ?? 0) > (ready.autoCloseDelay ?? 0), "a problem stays longer than good news")

    delay.apply(.transcriptionStarted, for: first)
    check(delay.phase == .transcribing && !delay.isFinal, "Retry moves it back to work")
  }

  do {
    section("SavedMeetingProgress: belongs to one meeting")
    var progress = SavedMeetingProgress(meeting: first)
    progress.apply(.audioSaved(expectsTranscript: true), for: first)
    progress.apply(.transcriptionStarted, for: later)
    check(progress.phase == .audioSaved, "another meeting's start is ignored")
    progress.apply(.transcriptionStarted, for: first)
    progress.apply(.transcriptReady, for: later)
    check(progress.phase == .transcribing, "another meeting's result is ignored")
    progress.apply(.problem, for: later)
    check(progress.phase == .transcribing, "another meeting's problem is ignored")
    check(progress.meeting == first, "the meeting never changes")
  }

  do {
    section("SavedMeetingPhase: each phase has text and no em dash")
    let phases: [SavedMeetingPhase] = [.saving, .audioSaved, .transcribing, .transcriptReady, .needsAttention]
    check(Set(phases.map(\.title)).count == phases.count, "each title is different")
    for phase in phases { check(!phase.title.contains("\u{2014}"), "no em dash in \(phase.title)") }
  }

  do {
    section("TranscriptionSteps: names each step of the work")
    let upload = TranscriptionStatusText.uploading
    let polling = TranscriptionStatusText.transcribing
    check(TranscriptionSteps.text(status: upload, writesNotes: false) == "Step 1 of 2: Uploading", "upload, two steps")
    check(TranscriptionSteps.text(status: polling, writesNotes: false) == "Step 2 of 2: Transcribing", "transcribing, two steps")
    check(TranscriptionSteps.text(status: upload, writesNotes: true) == "Step 1 of 3: Uploading", "upload, three steps")
    check(TranscriptionSteps.text(status: polling, writesNotes: true) == "Step 2 of 3: Transcribing", "transcribing, three steps")
    check(TranscriptionSteps.text(status: TranscriptionStatusText.writingNotes, writesNotes: true)
          == "Step 3 of 3: Writing notes", "writing notes is the third step")
    check(TranscriptionSteps.text(status: TranscriptionStatusText.requesting, writesNotes: false)
          == "Step 2 of 2: Transcribing", "the request belongs to the transcribing step")
    check(TranscriptionSteps.text(status: TranscriptionStatusText.queued, writesNotes: false)
          == "Step 2 of 2: Transcribing (in the queue)", "the queue is named")
    check(TranscriptionSteps.text(status: nil, writesNotes: false) == "Step 1 of 2: Starting", "no status yet")
    check(TranscriptionSteps.text(status: "Status: rerouted", writesNotes: false) == "Status: rerouted",
          "an unknown status is shown as it is")
  }
}
