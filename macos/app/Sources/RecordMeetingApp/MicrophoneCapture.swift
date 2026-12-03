import AVFoundation
import Foundation
import RecordMeetingCore

/// Captures the default input device via AVAudioEngine.
/// Resamples to 48 kHz mono Float32 before handing buffers to the mixer.
final class MicrophoneCapture {
  private let engine = AVAudioEngine()
  private let mixer: AudioMixer
  private let targetFormat: AVAudioFormat
  private var converter: AVAudioConverter?
  private var sourceFormat: AVAudioFormat?
  /// Logged once; the convert callback runs on the realtime audio thread.
  private var didLogConvertError = false
  /// True between `start()` and `stop()`; guards the configuration-change
  /// observer from reacting before/after the engine is ours to manage.
  private var isCapturing = false
  private var isPausedState = false
  /// Token for the `.AVAudioEngineConfigurationChange` observer registered in `start()`.
  private var configChangeObserver: NSObjectProtocol?
  /// True while a coalesced rebuild is waiting to run on the main queue.
  /// Connecting a Bluetooth headset posts several configuration changes in a
  /// row, and rebuilding the engine once per notification would tear down the
  /// graph we just built.
  private var rebuildScheduled = false
  /// How long to let Core Audio settle before reading the new input format.
  /// Read too early — inside the notification itself — and `inputNode` still
  /// reports the format of the device that is on its way out, so the tap is
  /// reinstalled against a device that will never deliver another buffer.
  private static let rebuildSettleDelay: TimeInterval = 0.4

  init(mixer: AudioMixer) throws {
    self.mixer = mixer
    guard let fmt = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: 48000,
      channels: 1,
      interleaved: false
    ) else {
      throw NSError(domain: "RecordMeeting", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Could not create target audio format"])
    }
    self.targetFormat = fmt
  }

  func start() throws {
    guard installTap() else {
      throw NSError(domain: "RecordMeeting", code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "No usable microphone input device"])
    }
    try engine.start()
    isCapturing = true
    isPausedState = false

    configChangeObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: .main
    ) { [weak self] _ in
      self?.handleConfigurationChange()
    }
  }

  func stop() {
    isCapturing = false
    // A rebuild already queued on the main queue checks `isCapturing` again,
    // so clearing the flag here is enough to make it a no-op.
    rebuildScheduled = false
    if let configChangeObserver {
      NotificationCenter.default.removeObserver(configChangeObserver)
      self.configChangeObserver = nil
    }
    engine.inputNode.removeTap(onBus: 0)
    if engine.isRunning {
      engine.stop()
    }
  }

  func pause() {
    isPausedState = true
    if engine.isRunning {
      engine.pause()
    }
  }

  func resume() throws {
    isPausedState = false
    if !engine.isRunning {
      try engine.start()
    }
  }

  deinit {
    if let configChangeObserver {
      NotificationCenter.default.removeObserver(configChangeObserver)
    }
  }

  /// (Re)installs the tap on the current input node using its current output
  /// format. Returns `false` if the input format is unusable (zero sample
  /// rate/channels), e.g. right after a device disconnects.
  @discardableResult
  private func installTap() -> Bool {
    let input = engine.inputNode
    let inFormat = input.outputFormat(forBus: 0)
    guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
      return false
    }
    self.sourceFormat = inFormat

    if inFormat.sampleRate != targetFormat.sampleRate || inFormat.channelCount != targetFormat.channelCount {
      self.converter = AVAudioConverter(from: inFormat, to: targetFormat)
    } else {
      self.converter = nil
    }
    didLogConvertError = false

    input.installTap(onBus: 0, bufferSize: 4800, format: inFormat) { [weak self] buffer, _ in
      self?.handle(buffer: buffer)
    }
    return true
  }

  /// Called on `.AVAudioEngineConfigurationChange` (e.g. a Bluetooth headset
  /// connecting). AVAudioEngine silently stops delivering audio on a device
  /// change, and swapping the tap alone is not enough to bring it back.
  ///
  /// The rebuild is deferred and coalesced: one device change arrives as a
  /// burst of notifications, and the first of them is too early to read the
  /// new input format from.
  private func handleConfigurationChange() {
    guard isCapturing, !rebuildScheduled else { return }
    Log.notice(.audio, "Audio engine configuration changed; reconfiguring mic input")
    rebuildScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.rebuildSettleDelay) { [weak self] in
      guard let self else { return }
      self.rebuildScheduled = false
      self.rebuild(reason: "configuration change")
    }
  }

  /// Rebuilds the capture graph from scratch. Called on a device change and by
  /// the stall watchdog when the mixer stops receiving frames.
  ///
  /// The engine has to be **stopped** before the input node is touched. A
  /// running engine keeps its input node bound to the device it started on, so
  /// `outputFormat(forBus:)` keeps describing a device that is already gone and
  /// the reinstalled tap never fires. Stopping and resetting first is what
  /// makes the node re-resolve the current default input device.
  ///
  /// Failures are logged, never thrown: the recording carries on, and the
  /// watchdog tries again a few seconds later.
  @discardableResult
  func rebuild(reason: String) -> Bool {
    guard isCapturing else { return false }
    Log.info(.audio, "Rebuilding mic capture (\(reason))")

    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    engine.reset()

    guard installTap() else {
      Log.error(.audio, "Microphone input format is unusable while rebuilding (\(reason))")
      return false
    }

    guard !isPausedState else { return true }
    engine.prepare()
    do {
      try engine.start()
    } catch {
      Log.error(
        .audio,
        "Failed to restart mic engine (\(reason)): \(error.localizedDescription)")
      return false
    }
    Log.info(.audio, "Mic capture rebuilt on \(sourceFormat?.sampleRate ?? 0) Hz input")
    return true
  }

  private func handle(buffer: AVAudioPCMBuffer) {
    let converted: AVAudioPCMBuffer
    if let converter, let source = sourceFormat {
      let ratio = targetFormat.sampleRate / source.sampleRate
      let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 16)
      guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
        return
      }
      var inputProvided = false
      var error: NSError?
      converter.convert(to: out, error: &error) { _, status in
        if inputProvided {
          status.pointee = .noDataNow
          return nil
        }
        inputProvided = true
        status.pointee = .haveData
        return buffer
      }
      if let error {
        if !didLogConvertError {
          didLogConvertError = true
          Log.error(.audio, "Mic resample failed: \(error.localizedDescription)")
        }
        return
      }
      converted = out
    } else {
      converted = buffer
    }

    guard let channelData = converted.floatChannelData?[0] else { return }
    let frames = Int(converted.frameLength)
    mixer.pushMicAudio(channelData, frames: frames)
  }
}
