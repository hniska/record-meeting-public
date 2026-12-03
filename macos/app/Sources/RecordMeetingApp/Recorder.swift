import AVFoundation
import Foundation
import RecordMeetingCore

@MainActor
final class Recorder: ObservableObject {
  @Published private(set) var isRecording = false
  @Published private(set) var isPaused = false
  @Published private(set) var transcriptionStatus: String?

  /// The clock and the level meters. Kept in their own observable object
  /// because they change many times a second, and the menu closes whenever an
  /// object it observes publishes. Only the panel and the menu-bar label
  /// observe this; `Recorder` itself stays quiet for the whole recording.
  let meters = RecordingMeters()

  private var tickTimer: Timer?

  /// Watches the audio file for a mic that has stopped feeding the mixer.
  /// Driven by the same one-second timer as the clock.
  private var micStall = MicStallWatch()

  /// Watches the two halves of the mix separately. A file that grows at the
  /// right speed can still be useless if one source stopped carrying sound,
  /// and that is invisible to `MicStallWatch`.
  private var channelSilence = ChannelSilenceWatch()

  /// Decides what the panel warns about. The result goes to `meters`, which
  /// the menu does not observe.
  private var captureHealth = CaptureHealth()

  /// The last answer of `OtherAppAudio`, so the log gets only the changes.
  private var otherAppWasPlaying = false

  /// Tells if speech is recorded too quietly. The panel then offers to raise
  /// the macOS input volume.
  private var micLevel = MicLevelWatch()
  /// The last verdict, so the log gets only the changes.
  private var micWasLow = false
  /// Seconds since the last level line in the log.
  private var secondsSinceLevelLog = 0

  /// Called when the microphone cannot be brought back. `AppState` turns this
  /// into a notification. A closure, not a `@Published` property, because the
  /// menu observes `Recorder` and publishing would close an open menu.
  var onMicrophoneLost: ((String) -> Void)?

  private var systemCapture: SystemAudioCapture?
  private var micCapture: MicrophoneCapture?
  private var mixer: AudioMixer?
  private var fileWriter: AudioFileWriter?
  private var currentOutputURL: URL?

  /// The file the current recording is writing to, or nil when not
  /// recording. Plain, not `@Published`: the menu observes `Recorder`, and
  /// this is read once at `start()` by whatever wants to pin a destination
  /// (see `LiveCardExtractor.start(destination:)`), never polled.
  var outputURL: URL? { currentOutputURL }

  /// `liveTap`, when given, receives the written samples for the optional
  /// live draft transcript. It is passed to `AudioMixer` at construction, so
  /// it can never be swapped while the audio thread is reading it.
  func start(liveTap: AudioMixer.LiveTap? = nil) async throws {
    guard !isRecording else { return }

    let url = try makeOutputURL()
    let writer = try AudioFileWriter(url: url, sampleRate: 48000, channels: 1)
    let mix = AudioMixer(
      writer: writer,
      levels: { [weak self] mic, sys in
        Task { @MainActor in
          self?.meters.setLevels(mic: mic, system: sys)
        }
      },
      liveTap: liveTap)

    let sys = SystemAudioCapture(mixer: mix)
    let mic = try MicrophoneCapture(mixer: mix)

    try sys.start()
    do {
      try mic.start()
    } catch {
      // Don't leave the system tap running if the mic failed to start.
      sys.stop()
      throw error
    }

    self.fileWriter = writer
    self.mixer = mix
    self.systemCapture = sys
    self.micCapture = mic
    self.currentOutputURL = url

    self.meters.start()
    self.isRecording = true
    self.isPaused = false
    self.micStall.reset()
    self.channelSilence.reset()
    self.captureHealth.reset()
    self.otherAppWasPlaying = false
    self.micLevel.reset()
    self.micWasLow = false
    self.secondsSinceLevelLog = 0
    let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.meters.tick()
        self?.checkMicrophone()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.tickTimer = timer
  }

  func pause() {
    guard isRecording, !isPaused else { return }
    // Order matters: mixer.setPaused(true) drains the mix queue and emits the
    // final zeroed levels. Then mic engine.pause() stops tap callbacks.
    mixer?.setPaused(true)
    micCapture?.pause()
    meters.pause()
    isPaused = true
  }

  func resume() throws {
    guard isRecording, isPaused else { return }
    // Try mic first. If engine.start() throws, leave all paused state intact
    // so the user can retry or stop cleanly.
    try micCapture?.resume()
    mixer?.setPaused(false)
    meters.resume()
    isPaused = false
    micStall.reset()
  }

  func stop() async -> URL? {
    guard isRecording else { return nil }
    tickTimer?.invalidate()
    tickTimer = nil

    micCapture?.stop()
    systemCapture?.stop()
    mixer?.finish()
    fileWriter?.close()

    let url = currentOutputURL

    micCapture = nil
    systemCapture = nil
    mixer = nil
    // Releasing the writer is what flushes the file — `close()` is a no-op,
    // AVAudioFile writes out on deinit. Do it here, before the caller waits
    // for the live draft, so a slow model can never delay the recording.
    fileWriter = nil
    currentOutputURL = nil

    isRecording = false
    isPaused = false
    micStall.reset()
    captureHealth.reset()
    micLevel.reset()
    micWasLow = false
    meters.stop()
    return url
  }

  /// One second of watchdog. The mic clock drives the mixer, so a file that
  /// stops growing while the recording runs unpaused means the microphone has
  /// stopped, however healthy AVAudioEngine claims to be.
  private func checkMicrophone() {
    guard let mixer else { return }
    // Cheap, and the only dependable way to notice a Bluetooth headset
    // leaving the SCO profile: Core Audio does not always say so.
    systemCapture?.pollDeviceState()
    let channelEvents = checkChannels(mixer)
    let framesWritten = mixer.writtenFrames()
    let verdict = micStall.observe(
      framesWritten: framesWritten,
      isRunning: isRecording,
      isPaused: isPaused)
    switch verdict {
    case .keepGoing:
      break
    case .restartMic:
      Log.error(.audio, "Microphone stopped feeding the mixer; rebuilding capture")
      micCapture?.rebuild(reason: "no audio reached the file")
    case .warnUser:
      let message = "The microphone stopped and could not be restarted. "
        + "Stop and start the recording to recover."
      Log.error(.audio, "Microphone lost; the audio file is no longer growing")
      captureHealth.microphoneLost(framesWritten: framesWritten)
      onMicrophoneLost?(message)
    }
    // A pause writes no frames and has no sound, and neither is a fault.
    if !isPaused {
      captureHealth.observe(
        events: channelEvents, framesWritten: framesWritten,
        otherAppPlaying: checkOtherAppAudio())
      captureHealth.setMicrophoneLevel(fix: checkMicrophoneLevel(mixer))
    }
    meters.setCaptureWarning(captureHealth.warning)
  }

  /// Raises the macOS input volume to `InputVolumeAdvice.target`. Called from
  /// the panel. The level check starts again from zero, so the warning goes
  /// away now and comes back only if speech stays quiet at the new volume.
  func raiseInputVolume() {
    let before = InputVolume.read().volume
    let target = InputVolumeAdvice.target
    if InputVolume.set(target) {
      Log.info(
        .audio,
        "Input volume raised from \(before.map { "\(Int(($0 * 100).rounded())) %" } ?? "unknown") "
          + "to \(Int(target * 100)) %")
    } else {
      Log.error(.audio, "Could not set the input volume")
    }
    micLevel.reset()
    micWasLow = false
    captureHealth.setMicrophoneLevel(fix: nil)
    meters.setCaptureWarning(captureHealth.warning)
  }

  /// What the user can do about a low microphone level, or nil.
  private func checkMicrophoneLevel(_ mixer: AudioMixer) -> MicVolumeFix? {
    micLevel.observe(micRMS: mixer.channelLevels().micRMS)
    logMicrophoneLevel()
    let isLow = micLevel.isLow
    guard isLow || micWasLow else { return nil }
    let reading = InputVolume.read()
    if isLow != micWasLow {
      micWasLow = isLow
      let voice = micLevel.voiceLevelDB.map { String(format: "%.0f dBFS", $0) } ?? "unknown"
      let volume = reading.volume.map { "\(Int(($0 * 100).rounded())) %" } ?? "unknown"
      if isLow {
        Log.notice(
          .audio,
          "Microphone level is low: voice at \(voice), input volume \(volume)"
            + (reading.settable ? "" : " (cannot be set)"))
      } else {
        Log.info(.audio, "Microphone level is normal again: voice at \(voice)")
      }
    }
    guard isLow else { return nil }
    return InputVolumeAdvice.fix(volume: reading.volume, settable: reading.settable)
  }

  /// One line a minute with the measured levels, so a report like "the sound
  /// was low" can be answered from the log after the meeting.
  private func logMicrophoneLevel() {
    secondsSinceLevelLog += 1
    guard secondsSinceLevelLog >= 60, let levels = micLevel.windowLevels else { return }
    secondsSinceLevelLog = 0
    let volume = InputVolume.read().volume.map { "\(Int(($0 * 100).rounded())) %" } ?? "unknown"
    Log.info(
      .audio,
      String(
        format: "Microphone level, last 60 s: loud %.0f dBFS, quiet %.0f dBFS, input volume %@",
        levels.loud, levels.quiet, volume))
  }

  /// Silent system audio is a fault only while another app plays audio. In a
  /// meeting with all people in the room, nothing plays.
  private func checkOtherAppAudio() -> Bool {
    let playing = OtherAppAudio.isPlaying()
    if playing != otherAppWasPlaying {
      otherAppWasPlaying = playing
      if playing {
        let apps = OtherAppAudio.playingBundleIDs().joined(separator: ", ")
        Log.info(.audio, "Another app started audio output: \(apps)")
      } else {
        Log.info(.audio, "No other app has audio output running")
      }
    }
    return playing
  }

  /// Writes down which half of the mix is carrying sound. Both sources can
  /// die without the file noticing: a Bluetooth headset that changes profile
  /// mid-recording keeps delivering buffers at the right rate, with nothing in
  /// them. Silence can be normal in a meeting, so this never interrupts the
  /// user. The events go to the log, and `CaptureHealth` shows a quiet line in
  /// the panel when a silence is long.
  private func checkChannels(_ mixer: AudioMixer) -> [ChannelAudioEvent] {
    guard isRecording, !isPaused else { return [] }
    let levels = mixer.channelLevels()
    let events = channelSilence.observe(micRMS: levels.micRMS, systemRMS: levels.systemRMS)
    for event in events {
      switch event {
      case .micReturned:
        Log.info(.audio, "Microphone is carrying sound")
      case .micWentSilent:
        Log.notice(.audio, "Microphone went silent while the recording is running")
      case .systemReturned:
        Log.info(.audio, "System audio is carrying sound")
      case .systemWentSilent:
        Log.notice(.audio, "System audio went silent while the recording is running")
      }
    }
    return events
  }

  private func makeOutputURL() throws -> URL {
    let dir = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(Constants.recordingsDirName, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd_HHmmss"
    let stamp = formatter.string(from: Date())
    return dir.appendingPathComponent("meeting_\(stamp).m4a")
  }

  /// Set through a method, not a plain `@Published` assignment: the poller
  /// reports the same status every three seconds, and publishing an unchanged
  /// value would rebuild, and so close, an open menu.
  func setTranscriptionStatus(_ status: String?) {
    guard status != transcriptionStatus else { return }
    transcriptionStatus = status
  }
}
