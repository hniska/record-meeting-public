import Foundation
import RecordMeetingCore

func runNotesAvailabilityTests() {
  let cli = URL(fileURLWithPath: "/opt/homebrew/bin/claude")

  do {
    section("NotesAvailability: the button is offered only when it can work")
    let ready = NotesAvailability.resolve(
      executable: cli, cliPathOverride: nil, isFinalTranscript: true)
    check(ready == .ready, "a final transcript and a CLI on disk can make notes")
    check(ready.canGenerate, "so the button is enabled")

    let draft = NotesAvailability.resolve(
      executable: cli, cliPathOverride: nil, isFinalTranscript: false)
    check(draft == .notFinalTranscript, "a live draft is not a final transcript")
    check(!draft.canGenerate, "so the button is disabled")
    check(draft.offersButton, "but still shown: creating the transcript fixes it")
  }

  do {
    section("NotesAvailability: without Claude Code there is no button")
    // A user who never installed Claude Code used to get an enabled button
    // that failed only after the click, with the error outside the Notes tab.
    let missing = NotesAvailability.resolve(
      executable: nil, cliPathOverride: nil, isFinalTranscript: true)
    check(missing == .cliMissing, "no CLI in the usual places is reported as missing")
    check(!missing.canGenerate, "the notes cannot be made")
    check(!missing.offersButton, "so no Generate Notes button is offered")
    check(missing.explanation.contains("Install Claude Code"),
          "the tab tells the user what to install")

    check(NotesAvailability.resolve(
      executable: nil, cliPathOverride: nil, isFinalTranscript: false) == .cliMissing,
          "a missing CLI is named first, because a transcript alone does not fix it")
    check(NotesAvailability.resolve(
      executable: nil, cliPathOverride: "   ", isFinalTranscript: true) == .cliMissing,
          "an empty path in Settings means auto-detect, so the CLI is missing")
  }

  do {
    section("NotesAvailability: a wrong path in Settings is the user's to fix")
    let wrong = NotesAvailability.resolve(
      executable: nil, cliPathOverride: "~/bin/claude", isFinalTranscript: true)
    check(wrong == .cliPathWrong("~/bin/claude"), "the path the user typed is kept")
    check(!wrong.offersButton, "no button is offered")
    check(wrong.explanation.contains("~/bin/claude"),
          "and the explanation names the path, so the mistake is visible")
  }
}
