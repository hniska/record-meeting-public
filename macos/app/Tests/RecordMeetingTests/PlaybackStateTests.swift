import Foundation
import RecordMeetingCore

func runPlaybackStateTests() {
  do {
    // The reported bug: a timestamp in Notes or Highlights started audio, and
    // nothing could stop it, because that path never set the playing state.
    section("PlaybackState: audio started from Notes can be stopped")
    var state = PlaybackState(duration: 600)
    check(state.seek(to: 42) == .play(from: 42), "a timestamp in the notes plays from that point")
    check(state.isPlaying, "and the state says that audio plays")
    check(state.togglePlay() == .pause, "so the play button pauses it")
    check(!state.isPlaying, "and the state says that audio stopped")
    check(state.togglePlay() == .resume, "the play button then continues from the same point")
  }

  do {
    section("PlaybackState: a transcript line")
    var state = PlaybackState(duration: 600)
    check(state.toggleLine(at: 90) == .play(from: 90), "a line starts audio at its time")
    check(state.startedFrom == 90, "and it is the line that plays")
    check(state.toggleLine(at: 90) == .pause, "a second click on the same line pauses")
    check(state.startedFrom == nil, "and no line plays now")
    _ = state.toggleLine(at: 90)
    check(state.toggleLine(at: 120) == .play(from: 120), "a different line moves the audio there")
    check(state.startedFrom == 120, "and that line is now the one that plays")
  }

  do {
    section("PlaybackState: a seek always plays")
    var state = PlaybackState(duration: 600)
    _ = state.seek(to: 10)
    check(state.seek(to: 10) == .play(from: 10), "the same timestamp again plays again, it does not pause")
  }

  do {
    section("PlaybackState: limits")
    var state = PlaybackState(duration: 100)
    check(state.seek(to: 500) == .play(from: 100), "a time after the end is moved to the end")
    check(state.seek(to: -3) == .play(from: 0), "a time before the start is moved to the start")
    var loading = PlaybackState()
    check(loading.seek(to: 500) == .play(from: 500), "the time is kept while the length is not known")
    check(PlaybackState.clamp(500, duration: 100) == 100, "and it is limited when the length arrives")
  }

  do {
    section("PlaybackState: the end, a stop and the scrubber")
    var state = PlaybackState(duration: 100)
    _ = state.toggleLine(at: 5)
    state.finished()
    check(!state.isPlaying, "audio that reaches the end does not play")
    check(state.startedFrom == nil, "and no line plays")
    _ = state.toggleLine(at: 5)
    state.scrubbed()
    check(state.isPlaying, "the scrubber does not stop audio that plays")
    check(state.startedFrom == nil, "but the audio is no longer at that line")
    state.stop()
    check(!state.isPlaying, "a stop ends playback")
  }

  do {
    section("Space key: the player gets it unless the user is typing or moved to a control")
    check(SpaceKeyRule.playerTakesSpace(focus: .control, focusCameFromTab: false),
          "a control the window focused by itself does not take Space from the player")
    check(!SpaceKeyRule.playerTakesSpace(focus: .control, focusCameFromTab: true),
          "a control the user reached with Tab keeps Space")
    check(!SpaceKeyRule.playerTakesSpace(focus: .editableText, focusCameFromTab: false),
          "a text field always keeps Space")
    check(SpaceKeyRule.playerTakesSpace(focus: .other, focusCameFromTab: true),
          "selectable transcript text does not need Space")
  }
}
