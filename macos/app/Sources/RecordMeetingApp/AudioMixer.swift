import Foundation

/// Mixes mic + system audio streams (both 48 kHz mono Float32) and writes
/// the result to disk. Mic clock drives output: each mic chunk is matched
/// to an equal-length pull from the system ring buffer; underruns become
/// silence, overruns are dropped.
///
/// Push paths are called from capture threads (mic from AVAudioEngine,
/// system from the Core Audio real-time thread). Mixing happens on a
/// serial dispatch queue so file I/O and level math never block capture.
final class AudioMixer {
  /// Hands the written samples, and the loudness of each source over the same
  /// span, to the live draft transcriber. Called on the mixer queue, after the
  /// file write, so recording always has priority.
  ///
  /// Set once at construction and never afterwards: a closure written from the
  /// main actor while the mixer queue reads it would be a data race.
  typealias LiveTap = (_ mixed: [Float], _ micRMS: Float, _ systemRMS: Float, _ startFrame: Int64)
    -> Void

  private let writer: AudioFileWriter
  private let queue = DispatchQueue(label: "se.niska.RecordMeeting.mixer")
  private let levels: (Float, Float) -> Void
  private let liveTap: LiveTap?

  /// Frames handed to the writer so far. Only touched on the mixer queue.
  /// This is the live tier's clock: `seconds = framesWritten / sampleRate`.
  /// A pause writes nothing, so this stays aligned with the audio file
  /// instead of drifting like a wall clock would.
  private var framesWritten: Int64 = 0

  /// A copy of `framesWritten` readable from any thread. The stall watchdog
  /// reads it on the main thread once a second; it gets its own lock so that
  /// poll never contends with the capture threads on `systemLock`.
  private var publishedFrames: Int64 = 0
  /// Loudness of each source over the most recent chunk, for the silence
  /// watch. RMS, not peak: a collapsed channel keeps enough bus noise to hold
  /// its peak up, and only the RMS shows that it stopped carrying anything.
  private var publishedMicRMS: Float = 0
  private var publishedSystemRMS: Float = 0
  private var framesLock = os_unfair_lock_s()

  private var systemBuffer = [Float]()
  private var systemLock = os_unfair_lock_s()
  private var finished = false
  /// Paused state. Read/written under `systemLock`. When paused, both push
  /// paths drop frames before they hit the mixer queue, and the queue block
  /// re-checks before any `writer.append(...)` / non-zero `levels(...)` call.
  private var isPaused = false

  /// Cap the system backlog (~1s @ 48 kHz). If the mic clock stalls or the
  /// system clock outpaces it, drop the oldest samples instead of growing
  /// the buffer without limit.
  private static let maxBufferedFrames = 48_000

  /// Soft-attenuate when summing so two full-scale streams don't clip.
  private let micGain: Float = 0.7
  private let systemGain: Float = 0.7

  init(
    writer: AudioFileWriter,
    levels: @escaping (Float, Float) -> Void,
    liveTap: LiveTap? = nil
  ) {
    self.writer = writer
    self.levels = levels
    self.liveTap = liveTap
  }

  func pushSystemAudio(_ ptr: UnsafePointer<Int16>, frames: Int) {
    // Fast path during pause: skip the Int16→Float allocation entirely.
    // The Core Audio process tap keeps firing, so cheapness matters.
    os_unfair_lock_lock(&systemLock)
    let pausedFast = isPaused
    os_unfair_lock_unlock(&systemLock)
    if pausedFast { return }

    var converted = [Float](repeating: 0, count: frames)
    converted.withUnsafeMutableBufferPointer { dst in
      let scale: Float = 1.0 / 32768.0
      for i in 0..<frames {
        dst[i] = Float(ptr[i]) * scale
      }
    }
    os_unfair_lock_lock(&systemLock)
    if !isPaused {
      systemBuffer.append(contentsOf: converted)
      if systemBuffer.count > Self.maxBufferedFrames {
        systemBuffer.removeFirst(systemBuffer.count - Self.maxBufferedFrames)
      }
    }
    os_unfair_lock_unlock(&systemLock)
  }

  func pushMicAudio(_ ptr: UnsafePointer<Float>, frames: Int) {
    // Fast path during pause: skip the mic copy + queue dispatch.
    // `engine.pause()` should stop this from being called at all, but
    // gate anyway in case a tap callback was in flight at pause time.
    os_unfair_lock_lock(&systemLock)
    let pausedFast = isPaused
    os_unfair_lock_unlock(&systemLock)
    if pausedFast { return }

    let micCopy = Array(UnsafeBufferPointer(start: ptr, count: frames))

    os_unfair_lock_lock(&systemLock)
    var sysSlice: [Float]
    if systemBuffer.count >= frames {
      sysSlice = Array(systemBuffer.prefix(frames))
      systemBuffer.removeFirst(frames)
    } else {
      sysSlice = systemBuffer
      systemBuffer.removeAll(keepingCapacity: true)
      sysSlice.append(contentsOf: [Float](repeating: 0, count: frames - sysSlice.count))
    }
    os_unfair_lock_unlock(&systemLock)

    queue.async { [weak self] in
      guard let self else { return }
      if self.finished { return }

      // Re-check paused: setPaused(true) may have flipped the flag after
      // this block was enqueued but before it ran. Closes the race so the
      // file size cannot grow once pause() returns.
      os_unfair_lock_lock(&self.systemLock)
      let paused = self.isPaused
      os_unfair_lock_unlock(&self.systemLock)
      if paused { return }

      var mixed = [Float](repeating: 0, count: frames)
      var micPeak: Float = 0
      var sysPeak: Float = 0
      // Sums of squares, for the RMS the speaker attributor compares. Peak
      // alone is too spiky to tell a talking microphone from a keyboard.
      var micEnergy: Float = 0
      var sysEnergy: Float = 0
      for i in 0..<frames {
        let m = micCopy[i]
        let s = sysSlice[i]
        mixed[i] = m * self.micGain + s * self.systemGain
        let am = abs(m)
        let asg = abs(s)
        if am > micPeak { micPeak = am }
        if asg > sysPeak { sysPeak = asg }
        micEnergy += m * m
        sysEnergy += s * s
      }
      self.writer.append(samples: mixed)
      self.levels(micPeak, sysPeak)

      // After the write, never before it: the draft transcript must not be
      // able to delay the recording.
      let startFrame = self.framesWritten
      self.framesWritten += Int64(frames)
      let n = Float(frames)
      os_unfair_lock_lock(&self.framesLock)
      self.publishedFrames = self.framesWritten
      self.publishedMicRMS = (micEnergy / n).squareRoot()
      self.publishedSystemRMS = (sysEnergy / n).squareRoot()
      os_unfair_lock_unlock(&self.framesLock)
      if let tap = self.liveTap {
        tap(mixed, (micEnergy / n).squareRoot(), (sysEnergy / n).squareRoot(), startFrame)
      }
    }
  }

  /// Frames handed to the writer so far, for the stall watchdog. Standing
  /// still while the recording runs unpaused means the mic clock has stopped,
  /// and with it the audio file.
  func writtenFrames() -> Int64 {
    os_unfair_lock_lock(&framesLock)
    let value = publishedFrames
    os_unfair_lock_unlock(&framesLock)
    return value
  }

  /// Loudness of each source over the most recent chunk, for the silence
  /// watch. Zero before the first chunk is mixed.
  func channelLevels() -> (micRMS: Float, systemRMS: Float) {
    os_unfair_lock_lock(&framesLock)
    let value = (publishedMicRMS, publishedSystemRMS)
    os_unfair_lock_unlock(&framesLock)
    return value
  }

  func finish() {
    queue.sync {
      finished = true
    }
  }

  func setPaused(_ paused: Bool) {
    os_unfair_lock_lock(&systemLock)
    isPaused = paused
    if paused {
      systemBuffer.removeAll(keepingCapacity: true)
    }
    os_unfair_lock_unlock(&systemLock)

    if paused {
      // Drain in-flight mix blocks before publishing the final zeroed
      // levels. The queue is serial, so this returns only after every
      // previously-enqueued block has run (and skipped via the re-check).
      queue.sync { self.levels(0, 0) }
    }
  }
}
