import Foundation
import RecordMeetingCore

/// Named like the type in audiotee, so its bridged domain has the same ending
/// as the real error. The test target does not import AudioTeeCore.
enum AudioTeeError: Error {
  case setupFailed
}

func runStartFailureTests() {
  func failure(_ domain: String, _ code: Int, _ text: String) -> RecordingStartFailure {
    RecordingStartFailure(
      error: NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: text]))
  }

  do {
    section("RecordingStartFailure: says that the recording did not start")
    let result = failure("RecordMeeting", 4, "No usable microphone input device")
    check(result.headline == "Recording did not start", "the headline is the fact")
    check(result.autoCloseDelay == 30, "it stays long enough to read, like a problem after Stop")
  }

  do {
    section("RecordingStartFailure: finds the page that can help")
    let mic = failure("RecordMeeting", 4, "No usable microphone input device")
    check(mic.privacyPage == .microphone, "no usable input points to the microphone page")
    check(!mic.reason.contains("input device"), "the reason is in plain words")
    check(failure("com.apple.coreaudio.avfaudio", -10875, "x").privacyPage == .microphone,
          "an audio engine that cannot start points to the microphone page")

    check(failure("RecordMeeting", 1, "No aggregate device").privacyPage == .systemAudio,
          "no aggregate device points to the system audio page")
    let tap = RecordingStartFailure(error: AudioTeeError.setupFailed)
    check(tap.privacyPage == .systemAudio, "an audiotee error points to the system audio page")
    check(tap.reason.contains("other apps"), "the reason names the sound from other apps")
  }

  do {
    section("RecordingStartFailure: offers no page when a page cannot help")
    let file = failure("RecordMeeting", 3, "Could not create the file")
    check(file.privacyPage == nil, "a file problem has no privacy page")
    check(file.reason == "Could not create the file", "and it shows the error text")

    let format = failure("RecordMeeting", 2, "Could not create target audio format")
    check(format.privacyPage == nil, "an internal format problem has no privacy page")

    let other = failure("NSCocoaErrorDomain", 513, "You do not have permission to save the file.")
    check(other.privacyPage == nil, "an unknown error has no privacy page")
    check(other.reason == "You do not have permission to save the file.", "it shows the error text")

    let empty = failure("Other", 1, "   ")
    check(!empty.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          "an error with no text still gives a reason")
  }

  do {
    section("RecordingStartFailure: links to the System Settings pages")
    check(RecordingStartFailure.PrivacyPage.microphone.url.absoluteString
          == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
          "the microphone page")
    check(RecordingStartFailure.PrivacyPage.systemAudio.url.absoluteString
          == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
          "the Screen & System Audio Recording page")
  }
}
