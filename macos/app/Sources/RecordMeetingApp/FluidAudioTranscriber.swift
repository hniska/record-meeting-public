import AVFoundation
import FluidAudio
import Foundation
import RecordMeetingCore

/// The only file in the app that imports FluidAudio.
///
/// One transcription stream over the mixed audio, not one per channel. Two
/// streams would mean two `SlidingWindowAsrManager` actors sharing one
/// `MLModel`, and Apple's documentation says a model instance must be used
/// from one thread or queue at a time. Actors do not serialise against each
/// other. One stream also halves the memory and processor cost.
///
/// Speaker labels come from the loudness of the two capture sources over the
/// same span, carried on each `LiveAudioChunk`. That is routing, not
/// diarization: the microphone also hears the loudspeaker.
final class FluidAudioTranscriber: LiveTranscribing {
  /// The measured short window. The benchmark gave 37.4 % word error rate at
  /// chunk 5 s / right 1 s against 37.1 % at the 11 s default, so the shorter
  /// window costs almost nothing and shows text five times sooner.
  /// left + chunk + right = 8 s, inside the model's fixed 15 s input.
  static let chunkSeconds = 5.0
  static let rightContextSeconds = 1.0
  static let leftContextSeconds = 2.0

  /// About 24 s of audio at the mixer's chunk size. The engine runs at 88-110
  /// times real time, so reaching this cap means something is badly wrong.
  private static let queueCapacity = 256
  /// Feed the engine in half-second batches, the size FluidAudio's own
  /// multi-stream example uses.
  private static let batchSeconds = 0.5

  private let queue = LiveAudioQueue(capacity: FluidAudioTranscriber.queueCapacity)
  private let manager: SlidingWindowAsrManager
  private let models: AsrModels
  private let sourceSampleRate: Double
  private let state = DispatchQueue(label: "se.niska.RecordMeeting.live.state")

  private let sourceFormat: AVAudioFormat
  private let targetFormat: AVAudioFormat
  /// Built once and reused. `SlidingWindowAsrManager.streamAudio` resamples
  /// internally, but `AudioConverter` builds a fresh `AVAudioConverter` and
  /// fresh buffers on every call, so we convert to 16 kHz ourselves.
  private let converter: AVAudioConverter

  /// State below is only touched inside `state`.
  private var attributor = SpeakerAttributor()
  private var accumulator = WindowAccumulator()
  private var pending: [Float] = []
  private var nextWindowStart = 0.0
  /// Decides whether silence from the engine is a failure or just a pause.
  private var stall = LiveStallWatch(silenceLimit: FluidAudioTranscriber.chunkSeconds * 6)

  private var drainTask: Task<Void, Never>?
  private var updateTask: Task<Void, Never>?

  /// Called whenever the draft changes. Hop to the main actor at the call site.
  let onTranscript: (LiveTranscript) -> Void
  /// Called when the tier must stop: audio was lost, so every later timestamp
  /// would be wrong. The recording carries on.
  let onFailure: (String) -> Void

  init(
    models: AsrModels,
    language: Language?,
    sourceSampleRate: Double,
    onTranscript: @escaping (LiveTranscript) -> Void,
    onFailure: @escaping (String) -> Void
  ) throws {
    self.models = models
    self.sourceSampleRate = sourceSampleRate
    self.onTranscript = onTranscript
    self.onFailure = onFailure

    let config = SlidingWindowAsrConfig(
      chunkSeconds: Self.chunkSeconds,
      hypothesisChunkSeconds: 1.0,
      leftContextSeconds: Self.leftContextSeconds,
      rightContextSeconds: Self.rightContextSeconds,
      minContextForConfirmation: 2.0,
      confirmationThreshold: 0.85,
      language: language
    )
    self.manager = SlidingWindowAsrManager(config: config)

    guard
      let source = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sourceSampleRate, channels: 1,
        interleaved: false),
      let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: source, to: target)
    else {
      throw LiveTranscriberError.cannotResample
    }
    self.sourceFormat = source
    self.targetFormat = target
    self.converter = converter
  }

  // MARK: - LiveTranscribing

  func start() async throws {
    try await manager.loadModels(models)
    try await manager.startStreaming(source: .microphone)
    // Read once, before audio flows: every access builds a new stream and
    // replaces the manager's continuation, so a second read would silently
    // detach the first consumer.
    let updates = await manager.transcriptionUpdates
    startConsumingUpdates(updates)
    startDraining()
  }

  /// Called on the mixer's serial queue. Does the least possible work.
  func append(_ chunk: LiveAudioChunk) {
    guard queue.offer(chunk) else {
      // The queue is full, so audio would be lost. Dropping it would break
      // the rule that the engine sees exactly what the file receives, and
      // every timestamp after the gap would be wrong. Stop instead.
      onFailure("The live draft fell behind and was stopped. Recording continues.")
      return
    }
  }

  func finish() async -> String {
    drainTask?.cancel()
    _ = await drainTask?.value
    drainTask = nil

    // Whatever the loop did not reach: the last chunks are the end of the
    // meeting, so losing them would truncate the draft.
    takeQueuedChunks()
    await flushPending(force: true)

    var tail = ""
    do {
      tail = try await manager.finish()
    } catch {
      Log.error(.transcription, "Live draft could not finish: \(error.localizedDescription)")
    }

    // `finish()` closes only the audio input. Without `cancel()` the update
    // stream never ends and the consumer task below hangs forever.
    await manager.cancel()
    _ = await updateTask?.value
    updateTask = nil

    state.sync {
      accumulator.promoteTail(tail, at: nextWindowStart, speaker: attributor.label(
        from: nextWindowStart, to: nextWindowStart + Self.chunkSeconds))
    }
    publish()
    return tail
  }

  /// The draft as it stands, for writing to `.live.txt`.
  var transcript: LiveTranscript {
    state.sync { accumulator.transcript }
  }

  // MARK: - Audio path

  private func startDraining() {
    drainTask = Task.detached(priority: .utility) { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        await self.drainOnce()
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
    }
  }

  private func drainOnce() async {
    if !takeQueuedChunks() {
      checkForStall()
      return
    }
    await flushPending(force: false)
  }

  /// Moves everything waiting into `pending` and records its loudness.
  /// Returns whether there was anything. Kept separate from `drainOnce` so
  /// `finish()` can use it without triggering the stall check.
  @discardableResult
  private func takeQueuedChunks() -> Bool {
    let chunks = queue.drain()
    guard !chunks.isEmpty else { return false }
    state.sync {
      stall.sawAudio()
      for chunk in chunks {
        let start = Double(chunk.startFrame) / sourceSampleRate
        let end = start + Double(chunk.samples.count) / sourceSampleRate
        attributor.record(
          micRMS: chunk.micRMS, systemRMS: chunk.systemRMS, from: start, to: end)
        pending.append(contentsOf: chunk.samples)
      }
    }
    return true
  }

  /// Feeds the engine in order, one batch at a time. Spawning a task per
  /// buffer would let them arrive out of order and corrupt the stream.
  private func flushPending(force: Bool) async {
    let batch = Int(Self.batchSeconds * sourceSampleRate)
    while true {
      let slice: [Float]? = state.sync {
        guard pending.count >= batch || (force && !pending.isEmpty) else { return nil }
        let take = min(batch, pending.count)
        let out = Array(pending.prefix(take))
        pending.removeFirst(take)
        return out
      }
      guard let samples = slice else { return }
      if let buffer = resample(samples) {
        await manager.streamAudio(buffer)
      }
    }
  }

  private func resample(_ samples: [Float]) -> AVAudioPCMBuffer? {
    let inFrames = AVAudioFrameCount(samples.count)
    guard inFrames > 0,
      let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: inFrames)
    else { return nil }
    input.frameLength = inFrames
    samples.withUnsafeBufferPointer { src in
      input.floatChannelData?[0].update(from: src.baseAddress!, count: samples.count)
    }

    let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
    let outCapacity = AVAudioFrameCount(Double(inFrames) * ratio) + 16
    guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity)
    else { return nil }

    var supplied = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
      if supplied {
        status.pointee = .noDataNow
        return nil
      }
      supplied = true
      status.pointee = .haveData
      return input
    }
    if let error {
      Log.error(.transcription, "Live draft resample failed: \(error.localizedDescription)")
      return nil
    }
    return output.frameLength > 0 ? output : nil
  }

  // MARK: - Text path

  private func startConsumingUpdates(
    _ updates: AsyncStream<SlidingWindowTranscriptionUpdate>
  ) {
    updateTask = Task.detached(priority: .utility) { [weak self] in
      for await update in updates {
        guard let self else { return }
        self.handle(update)
      }
    }
  }

  private func handle(_ update: SlidingWindowTranscriptionUpdate) {
    let text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let first = update.tokenTimings.first?.startTime
    let last = update.tokenTimings.last?.endTime

    state.sync {
      stall.sawText()
      let start = first ?? nextWindowStart
      let end = last ?? (start + Self.chunkSeconds)
      // One label for the whole window. A five-second window usually has one
      // dominant voice; finer attribution would need word-level alignment of
      // the decoded text against the token timings, which is a later step.
      let speaker = attributor.label(from: start, to: end)
      accumulator.upsert(
        windowStart: start, text: text, isConfirmed: update.isConfirmed, speaker: speaker)
      nextWindowStart = max(nextWindowStart, end)
      attributor.forget(before: start - Self.leftContextSeconds - Self.chunkSeconds)
    }
    publish()
  }

  /// The engine catches its own inference errors and keeps going, so a total
  /// failure never reaches us as a thrown error. Notice it by the silence —
  /// but only while audio is still arriving. A paused recording feeds the
  /// engine nothing, and reading that as a failure killed the draft for the
  /// rest of the meeting (`LiveSession.append` drops audio once the session
  /// has failed, so resuming brought nothing back).
  private func checkForStall() {
    let stalled: Bool = state.sync { stall.isStalled() }
    if stalled {
      onFailure("The live draft stopped producing text. Recording continues.")
    }
  }

  private func publish() {
    let snapshot = state.sync { accumulator.transcript }
    onTranscript(snapshot)
  }
}

enum LiveTranscriberError: LocalizedError {
  case cannotResample
  case modelsMissing

  var errorDescription: String? {
    switch self {
    case .cannotResample: return "Could not set up audio conversion for the live draft."
    case .modelsMissing: return "The speech model is not downloaded yet."
    }
  }
}
