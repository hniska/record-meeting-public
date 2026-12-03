import AudioTeeCore
import CoreAudio
import Darwin
import Foundation
import RecordMeetingCore

/// Captures system-wide audio via Core Audio process tap (audiotee).
/// Excludes the recorder's own PID to prevent feedback loops.
/// PCM is delivered Int16 mono interleaved @ 48 kHz.
///
/// The tap is built with no device UID, so Core Audio resolves it to the
/// system default output device once, at creation, and never follows it
/// afterwards. Because meetings routinely start on the speakers and continue
/// on a headset, this watches the default output device and rebuilds the tap
/// whenever it moves. Everything here runs on the main queue: `start()` and
/// `stop()` are called from `Recorder` (`@MainActor`), and the device listener
/// is registered against `DispatchQueue.main`, so the tap is only ever built
/// or torn down from one thread.
final class SystemAudioCapture {
  private let handler: SystemAudioHandler
  private var manager: AudioTapManager?
  private var recorder: AudioRecorder?
  /// True between `start()` and `stop()`. Guards the device listener from
  /// rebuilding a tap that is on its way out.
  private var isCapturing = false
  private var watch = DefaultOutputDeviceWatch()
  /// Held so the same block can be handed back to Core Audio on removal.
  private var listener: AudioObjectPropertyListenerBlock?
  /// The same, for the nominal-sample-rate listener, which is registered on
  /// the output device itself rather than on the system object — and so has to
  /// be moved whenever the tap is rebuilt on a different device.
  private var rateListener: AudioObjectPropertyListenerBlock?
  private var rateListenerDeviceID: AudioObjectID?
  /// When the tap was last rebuilt, and whether a check is already waiting.
  /// Building the tap wraps the output device in an aggregate device, which
  /// can itself disturb the rate we are listening to. Without a floor between
  /// rebuilds that would be a loop; with one, the worst case is a slow flap
  /// that is plain to see in the log.
  private var lastRebuildAt: Date?
  private var deferredCheckScheduled = false
  private static let minimumRebuildInterval: TimeInterval = 2.0

  init(mixer: AudioMixer) {
    self.handler = SystemAudioHandler(mixer: mixer)
  }

  func start() throws {
    guard !isCapturing else { return }
    try openTap()
    isCapturing = true
    let deviceID = Self.defaultOutputDeviceID()
    let rate = deviceID.flatMap(Self.deviceSampleRate)
    watch.bind(to: deviceID, sampleRate: rate)
    Log.info(.audio, "System audio tap bound to device \(deviceID.map(String.init) ?? "?") "
      + "at \(rate.map { String(Int($0)) } ?? "?") Hz")
    addDeviceListener()
    addRateListener(for: deviceID)
  }

  func stop() {
    isCapturing = false
    lastRebuildAt = nil
    // A deferred check already on the main queue re-checks `isCapturing`,
    // so clearing the flag here is enough to make it a no-op.
    deferredCheckScheduled = false
    removeDeviceListener()
    removeRateListener()
    closeTap()
  }

  deinit {
    removeDeviceListener()
    removeRateListener()
  }

  /// Builds the tap, wraps it in an aggregate device and starts reading it.
  private func openTap() throws {
    let config = TapConfiguration(
      processes: [getpid()],
      muteBehavior: .unmuted,
      isExclusive: true,
      isMono: true
    )
    let mgr = AudioTapManager()
    do {
      try mgr.setupAudioTap(with: config)
      guard let deviceID = mgr.getDeviceID() else {
        throw NSError(domain: "RecordMeeting", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "No aggregate device"])
      }
      let rec = try AudioRecorder(
        deviceID: deviceID,
        outputHandler: handler,
        convertToSampleRate: 48000,
        chunkDuration: 0.1
      )
      try rec.startRecording()
      self.manager = mgr
      self.recorder = rec
    } catch {
      Log.error(.audio, "System audio capture failed to start: \(error.localizedDescription)")
      throw error
    }
  }

  /// Order matters: stop reading before the aggregate device goes away.
  /// `AudioTapManager` destroys the tap and the aggregate device in `deinit`,
  /// so dropping the reference is the teardown.
  private func closeTap() {
    recorder?.stopRecording()
    recorder = nil
    manager = nil
  }

  /// The default output device moved, so the old tap is now reading a device
  /// nobody listens to. Build a new one.
  ///
  /// The changeover costs a fraction of a second of system audio. That does
  /// not shift the recording: the mic clock is the master, and the mixer pads
  /// a short system-side gap with silence.
  private func rebuild(reason: String) {
    Log.notice(.audio, "\(reason); rebuilding the system audio tap")
    closeTap()
    do {
      try openTap()
      // The tap may now belong to a different device, so the rate listener has
      // to follow it. `watch` was already rebound by `shouldRebuild`.
      addRateListener(for: watch.boundDeviceID)
      Log.info(
        .audio,
        "System audio tap rebuilt on device \(watch.boundDeviceID.map(String.init) ?? "?") "
          + "at \(watch.boundSampleRate.map { String(Int($0)) } ?? "?") Hz")
    } catch {
      // The recording carries on with the microphone alone rather than
      // failing. `isCapturing` stays true, so the next device change is
      // another chance to get system audio back.
      Log.error(.audio, "Could not rebuild the system audio tap: \(error.localizedDescription)")
    }
  }

  /// Checked once a second by `Recorder`, as a backstop under the two
  /// listeners.
  ///
  /// Core Audio announced a Bluetooth headset entering the SCO profile
  /// (44.1 kHz to 16 kHz) but sent nothing at all when it left again, and the
  /// tap stayed bound to a rate the device no longer ran at for the rest of
  /// the meeting. Reading the property is cheap and says what is true now, so
  /// the notification is treated as an optimisation and this as the truth.
  func pollDeviceState() {
    evaluate("Output device sample rate changed")
  }

  /// Reads the current device and rate and rebuilds if either moved. Both
  /// listeners and the poll funnel through here, because a profile switch can
  /// arrive as either kind of notification, or as neither.
  private func evaluate(_ reason: String) {
    guard isCapturing else { return }
    // Too soon after the last rebuild: look again once the floor has passed,
    // rather than dropping the notification, so a real change is never lost.
    if let last = lastRebuildAt,
      Date().timeIntervalSince(last) < Self.minimumRebuildInterval {
      guard !deferredCheckScheduled else { return }
      deferredCheckScheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.minimumRebuildInterval) {
        [weak self] in
        guard let self else { return }
        self.deferredCheckScheduled = false
        self.evaluate(reason)
      }
      return
    }
    let deviceID = Self.defaultOutputDeviceID()
    let rate = deviceID.flatMap(Self.deviceSampleRate)
    guard watch.shouldRebuild(observed: deviceID, sampleRate: rate, isCapturing: isCapturing)
    else { return }
    lastRebuildAt = Date()
    rebuild(reason: reason)
  }

  private static var defaultOutputAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  /// The device Core Audio would give a tap right now, or nil when it cannot
  /// be read. Nil is deliberately not treated as a change.
  private static func defaultOutputDeviceID() -> UInt32? {
    var address = defaultOutputAddress
    var deviceID = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
    guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else { return nil }
    return deviceID
  }

  private static var nominalSampleRateAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyNominalSampleRate,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  /// The rate a device is running at, or nil when it cannot be read. Nil is
  /// deliberately not treated as a change.
  private static func deviceSampleRate(_ deviceID: AudioObjectID) -> Double? {
    var address = nominalSampleRateAddress
    var rate = Double(0)
    var size = UInt32(MemoryLayout<Double>.size)
    let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
    guard status == noErr, rate > 0 else { return nil }
    return rate
  }

  /// Watches the bound device's nominal sample rate. This is what catches a
  /// Bluetooth headset switching between A2DP and HFP: the default output
  /// device does not move, so the listener above never fires, and only the
  /// rate changing gives it away.
  private func addRateListener(for deviceID: AudioObjectID?) {
    removeRateListener()
    guard let deviceID else { return }
    var address = Self.nominalSampleRateAddress
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.evaluate("Output device changed sample rate")
    }
    let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block)
    guard status == noErr else {
      Log.error(
        .audio,
        "Could not watch the output sample rate (status \(status)); a headset changing "
          + "profile during a recording will silence system audio")
      return
    }
    rateListener = block
    rateListenerDeviceID = deviceID
  }

  private func removeRateListener() {
    guard let rateListener, let rateListenerDeviceID else { return }
    var address = Self.nominalSampleRateAddress
    AudioObjectRemovePropertyListenerBlock(
      rateListenerDeviceID, &address, DispatchQueue.main, rateListener)
    self.rateListener = nil
    self.rateListenerDeviceID = nil
  }

  private func addDeviceListener() {
    var address = Self.defaultOutputAddress
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      // Core Audio sends several notifications for one device change; the
      // watch answers true only for the first that actually moved.
      self?.evaluate("Default output device changed")
    }
    let status = AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
    guard status == noErr else {
      Log.error(
        .audio,
        "Could not watch the default output device (status \(status)); "
          + "changing output during a recording will silence system audio")
      return
    }
    listener = block
  }

  private func removeDeviceListener() {
    guard let listener else { return }
    var address = Self.defaultOutputAddress
    AudioObjectRemovePropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
    self.listener = nil
  }
}

/// Real-time-thread output handler. Copies Int16 bytes into the mixer's
/// system-audio ring buffer without allocating; the mixer handles
/// downstream work on its own queue.
private final class SystemAudioHandler: AudioOutputHandler {
  private let mixer: AudioMixer

  init(mixer: AudioMixer) {
    self.mixer = mixer
  }

  func handleAudioData(_ pointer: UnsafeRawPointer, count: Int) {
    let frames = count / MemoryLayout<Int16>.size
    let buf = pointer.assumingMemoryBound(to: Int16.self)
    mixer.pushSystemAudio(buf, frames: frames)
  }

  func handleMetadata(_ metadata: AudioStreamMetadata) {}
  func handleStreamStart() {}
  func handleStreamStop() {}
}
