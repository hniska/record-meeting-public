import AVFoundation
import Foundation
import RecordMeetingCore

/// Writes Float32 PCM samples to an .m4a (AAC) file using AVAudioFile.
final class AudioFileWriter {
  private let file: AVAudioFile
  private let format: AVAudioFormat
  /// Set after the first write error is logged, so we log it once rather than
  /// formatting a message on every buffer on the realtime audio path.
  private var didLogWriteError = false

  init(url: URL, sampleRate: Double, channels: AVAudioChannelCount) throws {
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: sampleRate,
      AVNumberOfChannelsKey: channels,
      AVEncoderBitRateKey: 64_000,
    ]
    self.file = try AVAudioFile(forWriting: url, settings: settings)
    guard let fmt = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: sampleRate,
      channels: channels,
      interleaved: false
    ) else {
      throw NSError(domain: "RecordMeeting", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Could not create PCM format"])
    }
    self.format = fmt
  }

  func append(samples: [Float]) {
    let frames = AVAudioFrameCount(samples.count)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
      return
    }
    buffer.frameLength = frames
    if let channel = buffer.floatChannelData?[0] {
      samples.withUnsafeBufferPointer { src in
        channel.update(from: src.baseAddress!, count: samples.count)
      }
    }
    do {
      try file.write(from: buffer)
    } catch {
      // Surfacing this on the audio path would block; swallow and let
      // the user notice on playback. Log it once (Log enqueues off-thread)
      // so a failed recording is at least diagnosable afterwards.
      if !didLogWriteError {
        didLogWriteError = true
        Log.error(.audio, "Audio file write failed: \(error.localizedDescription)")
      }
    }
  }

  func close() {
    // AVAudioFile flushes on deinit; nothing explicit required.
  }
}
