import Foundation
import RecordMeetingCore

func runTranscribeAgainTests() {
  section("TranscribeAgain: when a transcript can be made again")
  check(TranscribeAgain.isOffered(status: .transcriptReady, hasTranscript: true),
        "a finished meeting can be transcribed again")
  check(TranscribeAgain.isOffered(status: .needsAttention("Transcription failed: x"), hasTranscript: true),
        "a failed redo that kept the old transcript can be tried again")
  check(!TranscribeAgain.isOffered(status: .audioSaved, hasTranscript: false),
        "with no transcript, Create Transcript is the action")
  check(!TranscribeAgain.isOffered(status: .needsAttention("Transcription failed: x"), hasTranscript: false),
        "with no transcript, Retry is the action")
  check(!TranscribeAgain.isOffered(status: .recording, hasTranscript: true), "not while recording")
  check(!TranscribeAgain.isOffered(status: .paused, hasTranscript: true), "not while paused")
  check(!TranscribeAgain.isOffered(status: .transcribing, hasTranscript: true), "not while transcribing")

  section("TranscribeAgain: the question says what will happen")
  let plain = TranscribeAgain.message(writesNotes: false, hasNotes: false)
  check(plain.contains("sent to AssemblyAI"), "says the audio leaves this Mac")
  check(plain.contains("replaces"), "says the transcript is replaced")
  check(plain.contains("speaker names"), "says speaker names are lost")
  check(plain.contains("fails"), "says what a failed run does")
  check(!plain.contains("notes"), "no notes and none to write: says nothing about notes")
  check(TranscribeAgain.message(writesNotes: false, hasNotes: true).contains("notes do not change"),
        "the setting is off: existing notes stay")
  check(TranscribeAgain.message(writesNotes: true, hasNotes: true).contains("notes are replaced"),
        "the setting is on: existing notes are written again")
  let firstNotes = TranscribeAgain.message(writesNotes: true, hasNotes: false)
  check(firstNotes.contains("notes are written") && !firstNotes.contains("replaced by"),
        "the setting is on and no notes exist: nothing to replace")

  section("TranscribeAgain: the viewer reads the file again when the work ends")
  let audio = URL(fileURLWithPath: "/tmp/meeting_a.m4a")
  let other = URL(fileURLWithPath: "/tmp/meeting_b.m4a")
  check(TranscribeAgain.workFinished(for: audio.diarizedTranscriptURL, was: audio, is: nil),
        "the work on this meeting ended")
  check(!TranscribeAgain.workFinished(for: audio.diarizedTranscriptURL, was: other, is: nil),
        "work on another meeting changes nothing here")
  check(!TranscribeAgain.workFinished(for: audio.diarizedTranscriptURL, was: nil, is: audio),
        "work that starts changes nothing yet")
  check(!TranscribeAgain.workFinished(for: audio.diarizedTranscriptURL, was: nil, is: nil),
        "no work at all")

  section("TranscriptionProblem: a failed redo keeps the old transcript")
  let failed = TranscriptionProblem(message: "Transcription failed: HTTP 500", transcriptKept: true)
  check(failed.headline == "Transcription failed. The current transcript is kept.",
        "a failed redo says the transcript is still there")
  let notStarted = TranscriptionProblem(message: "Transcription not started: no AssemblyAI key.", transcriptKept: true)
  check(notStarted.headline == "Transcription not started. The current transcript is kept.",
        "a redo that did not start says so too")
  check(notStarted.needsKeySetup, "the key problem is still found")
  check(TranscriptionProblem(message: "Transcription failed: x").headline == "Audio saved. Transcription failed.",
        "with no transcript the old sentence stays")

  section("Recording panel: the language this recording uses")
  check(RecordingPanelTitle.text(isPaused: false, language: "Swedish") == "Recording · Swedish", "recording")
  check(RecordingPanelTitle.text(isPaused: true, language: "Swedish") == "Paused · Swedish", "paused")
  check(SessionPreferences(language: "sv", transcribeAfterRecording: true).languageTitle == "Swedish", "Swedish")
  check(SessionPreferences(language: "en", transcribeAfterRecording: true).languageTitle == "English", "English")
  check(SessionPreferences(language: nil, transcribeAfterRecording: true).languageTitle == "Auto-detect", "no code means auto-detect")
}
