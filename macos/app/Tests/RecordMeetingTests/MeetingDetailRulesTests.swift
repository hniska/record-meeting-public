import Foundation
import RecordMeetingCore

func runMeetingDetailRulesTests() {
  do {
    section("TranscriptionProblem: what the banner offers")
    let noKey = TranscriptionProblem(
      message: "Transcription not started: no AssemblyAI key. Set it up in Settings.")
    check(noKey.needsKeySetup, "a missing key needs setup")
    check(noKey.headline == "Audio saved. Transcription not started.", "and it did not start")

    let unreadable = TranscriptionProblem(
      message: "Transcription not started: the AssemblyAI key could not be read.")
    check(unreadable.needsKeySetup, "a key that cannot be read needs setup")

    let readBack = TranscriptionProblem(
      message: "Transcription not started: the AssemblyAI key could not be read back.")
    check(readBack.needsKeySetup, "a key that cannot be read back needs setup")

    let busy = TranscriptionProblem(
      message: "Transcription not started: another transcription was running.")
    check(!busy.needsKeySetup, "another transcription is not a key problem")
    check(busy.headline == "Audio saved. Transcription not started.", "and it did not start")

    let network = TranscriptionProblem(
      message: "Transcription failed: The Internet connection appears to be offline.")
    check(!network.needsKeySetup, "a network failure is not a key problem")
    check(network.headline == "Audio saved. Transcription failed.", "and it failed")

    let rejected = TranscriptionProblem(
      message: "Transcription failed: HTTP 401: {\"error\": \"Authentication error\"}")
    check(rejected.needsKeySetup, "a key that AssemblyAI refuses needs setup")
    check(rejected.headline == "Audio saved. Transcription failed.", "and it failed")

    let server = TranscriptionProblem(message: "Transcription failed: HTTP 500: 4401 items")
    check(!server.needsKeySetup, "a server error that contains the digits 401 is not a key problem")
  }

  do {
    section("SpeakerDisplay: names on the screen")
    check(SpeakerDisplay.name("SPEAKER_A") == "Speaker A", "a letter label reads as words")
    check(SpeakerDisplay.name("SPEAKER_12") == "Speaker 12", "a number label reads as words")
    check(SpeakerDisplay.name("YOU") == "You", "a saved draft reads like the live view")
    check(SpeakerDisplay.name("OTHERS") == "Others", "for both sides of the draft")
    check(!SpeakerDisplay.isPlaceholder("YOU"), "and the draft side is not an unnamed speaker")
    check(SpeakerDisplay.name("Anna") == "Anna", "a real name does not change")
    check(SpeakerDisplay.name("SPEAKER_") == "SPEAKER_", "a label with no suffix does not change")
    check(SpeakerDisplay.name("Speaker_a") == "Speaker_a", "only the exact file label changes")
    check(SpeakerDisplay.isPlaceholder("SPEAKER_B"), "a file label is a placeholder")
    check(!SpeakerDisplay.isPlaceholder("Anna"), "a real name is not")
  }

  do {
    section("SpeakerDisplay: one color per speaker")
    let colors = SpeakerDisplay.colorIndices(
      labels: ["SPEAKER_B", "SPEAKER_A", "SPEAKER_B", "SPEAKER_C"], paletteSize: 2)
    check(colors["SPEAKER_B"] == 0, "the first speaker gets the first color")
    check(colors["SPEAKER_A"] == 1, "the next speaker gets the next color")
    check(colors["SPEAKER_C"] == 0, "the colors repeat after the end of the palette")
    let renamed = SpeakerDisplay.colorIndices(
      labels: ["Anna", "SPEAKER_A", "Anna", "SPEAKER_C"], paletteSize: 2)
    check(renamed["Anna"] == colors["SPEAKER_B"], "a rename does not change the color")
    check(SpeakerDisplay.colorIndices(labels: ["A"], paletteSize: 0).isEmpty, "an empty palette is safe")
  }

  do {
    section("SpeakerDisplay: the label shows once per run of lines")
    check(
      SpeakerDisplay.runStarts(["A", "A", "B", "A", "A"]) == [true, false, true, true, false],
      "only the first line of each run has the label")
    check(SpeakerDisplay.runStarts([]).isEmpty, "no lines, no labels")
  }

  do {
    section("URL.isSameRecording: per-meeting state")
    let audio = URL(fileURLWithPath: "/r/meeting_1.m4a")
    check(
      audio.isSameRecording(as: URL(fileURLWithPath: "/r/meeting_1.diarized.txt")),
      "the audio and the final transcript are one meeting")
    check(
      audio.isSameRecording(as: URL(fileURLWithPath: "/r/meeting_1.live.txt")),
      "the audio and the draft are one meeting")
    check(
      URL(fileURLWithPath: "/r/meeting_1.diarized.txt").isSameRecording(
        as: URL(fileURLWithPath: "/r/meeting_1.live.txt")),
      "the two transcripts are one meeting")
    // The reported bug: every meeting showed "Writing notes" during the work
    // on one meeting.
    check(
      !audio.isSameRecording(as: URL(fileURLWithPath: "/r/meeting_2.diarized.txt")),
      "a different meeting is not the same one")
    check(
      !audio.isSameRecording(as: URL(fileURLWithPath: "/other/meeting_1.m4a")),
      "the same name in a different folder is not the same one")
  }

  do {
    section("ScrollFollowRule: the reader scrolls, new text does not")
    let threshold = ScrollFollowRule.bottomThreshold
    let bottom = ScrollSample(offset: 1000, contentHeight: 1500, viewportHeight: 500)

    let up = ScrollSample(offset: 800, contentHeight: 1500, viewportHeight: 500)
    check(!ScrollFollowRule.next(follow: true, previous: bottom, current: up), "scrolling up stops the follow")

    let grown = ScrollSample(offset: 1000, contentHeight: 1700, viewportHeight: 500)
    check(ScrollFollowRule.next(follow: true, previous: bottom, current: grown), "new text does not stop the follow")

    let shrunk = ScrollSample(offset: 900, contentHeight: 1400, viewportHeight: 300)
    check(ScrollFollowRule.next(follow: true, previous: bottom, current: shrunk), "a rewrite that shortens the text does not stop it")

    let bounce = ScrollSample(offset: 1000 - threshold / 2, contentHeight: 1500, viewportHeight: 500)
    check(ScrollFollowRule.next(follow: true, previous: bottom, current: bounce), "a small bounce at the end does not stop it")

    check(ScrollFollowRule.next(follow: false, previous: up, current: bottom), "scrolling back to the end starts the follow")

    let stillUp = ScrollSample(offset: 900, contentHeight: 1500, viewportHeight: 500)
    check(!ScrollFollowRule.next(follow: false, previous: up, current: stillUp), "scrolling part of the way does not")

    check(!ScrollFollowRule.next(follow: false, previous: bottom, current: grown), "new text does not start a follow that the user stopped")
  }
}
