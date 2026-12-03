import AVFoundation
import FluidAudio
import Foundation
import RecordMeetingCore

/// Owns the live draft tier and keeps it away from the recording path.
///
/// Every entry point here either succeeds or reports a status. None of them
/// throws into `Recorder` or `AppState`, so a live failure can never stop a
/// recording, block the audio file, or skip the accurate transcription that
/// follows. That promise covers thrown errors and a slow back end. It cannot
/// cover an out-of-memory condition or a crash inside Core ML, because the
/// model runs in this process.
@MainActor
final class LiveTranscriptStore: ObservableObject {
  /// The rolling text. Held apart from this object so that text arriving every
  /// few seconds cannot rebuild, and so close, the open menu.
  let draft = LiveDraft()
  @Published private(set) var status: LiveStatus = .off
  /// Whether the next recording also produces a draft. Published, so the menu
  /// item and the Settings toggle always show the same thing.
  @Published private(set) var isEnabled = LivePreferences.isEnabled()
  /// Set when the model could not be downloaded, for Settings to show.
  @Published var setupError: String?

  /// How long to wait for the engine to hand back its closing text before
  /// giving up. The audio file is already flushed by this point.
  private static let finishTimeout: TimeInterval = 8

  var transcript: LiveTranscript { draft.transcript }

  private var session: LiveSession?
  private var transcriber: FluidAudioTranscriber?

  var isActive: Bool {
    switch status {
    case .running, .degraded, .loadingModel: return true
    case .off, .failed: return false
    }
  }

  /// True once a tier has been built for this recording, even after it failed.
  /// A failed tier still has tasks to tear down and text worth saving.
  var needsFinishing: Bool { transcriber != nil }

  /// Turning it on needs the speech model, so ask before spending the
  /// download. The flag only sticks once the model is on disk, so the toggle
  /// can never promise a draft the app cannot produce.
  func setEnabled(_ enabled: Bool) {
    setupError = nil
    guard enabled else {
      isEnabled = false
      LivePreferences.setEnabled(false)
      return
    }
    if Self.isModelDownloaded {
      isEnabled = true
      LivePreferences.setEnabled(true)
      return
    }
    guard LiveModelPrompt.confirmDownload() else {
      isEnabled = false
      return
    }
    startDownload()
  }

  func startDownload() {
    Task { @MainActor in
      let ok = await downloadModel()
      isEnabled = ok
      LivePreferences.setEnabled(ok)
      if !ok {
        setupError = "Could not download the speech model. The live draft stays off."
      }
    }
  }

  // MARK: - Model

  static var isModelDownloaded: Bool {
    AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory())
  }

  /// Roughly what the user is asked to accept before the first download.
  static let modelDownloadSizeText = "about 600 MB"

  /// Downloads the model, reporting progress. Never throws into the caller's
  /// recording path — it is only ever called from Settings or the toggle.
  func downloadModel() async -> Bool {
    status = .loadingModel(0)
    do {
      _ = try await AsrModels.downloadAndLoad(progressHandler: { [weak self] progress in
        Task { @MainActor in
          self?.status = .loadingModel(progress.fractionCompleted)
        }
      })
      status = .off
      return true
    } catch {
      Log.error(.transcription, "Live model download failed: \(error.localizedDescription)")
      status = .failed(error.localizedDescription)
      return false
    }
  }

  // MARK: - Lifecycle

  /// Starts the tier and returns the tap to hand to `AudioMixer`.
  /// Returns `nil` when the tier could not start; the caller records anyway.
  /// `languageCode` is an ISO code such as "sv", or nil to let the model
  /// decide. It only narrows which scripts the decoder may emit.
  func start(languageCode: String?, sourceSampleRate: Double) async -> AudioMixer.LiveTap? {
    let language = languageCode.flatMap(Language.init(rawValue:))
    draft.transcript = LiveTranscript()
    guard Self.isModelDownloaded else {
      status = .failed(LiveTranscriberError.modelsMissing.localizedDescription)
      return nil
    }

    do {
      let models = try await AsrModels.downloadAndLoad()
      let live = try FluidAudioTranscriber(
        models: models,
        language: language,
        sourceSampleRate: sourceSampleRate,
        onTranscript: { [weak self] latest in
          Task { @MainActor in self?.draft.transcript = latest }
        },
        onFailure: { [weak self] reason in
          Task { @MainActor in self?.markFailed(reason) }
        }
      )
      let session = LiveSession(transcriber: live)
      await session.start()
      guard session.isRunning else {
        status = session.status
        return nil
      }
      self.transcriber = live
      self.session = session
      status = .running
      return { [weak session] mixed, micRMS, systemRMS, startFrame in
        session?.append(
          LiveAudioChunk(
            samples: mixed, startFrame: startFrame, micRMS: micRMS, systemRMS: systemRMS))
      }
    } catch {
      Log.error(.transcription, "Live draft could not start: \(error.localizedDescription)")
      status = .failed(error.localizedDescription)
      return nil
    }
  }

  /// Closes the tier and returns the finished draft. Call this only after the
  /// audio file has been finalised, and never let it block that.
  func finish() async -> LiveTranscript {
    guard let transcriber else {
      status = .off
      return transcript
    }
    let session = self.session
    self.session = nil
    self.transcriber = nil

    // Tear down even when the tier already failed: the engine's tasks are
    // still running, and the text it produced before the failure is real.
    let finished = await withTimeout(Self.finishTimeout) {
      if let session, session.isRunning || session.status == .degraded {
        _ = await session.finish()
      } else {
        _ = await transcriber.finish()
      }
      return transcriber.transcript
    }
    if let finished {
      draft.transcript = finished
    } else {
      Log.error(.transcription, "Live draft did not finish in time; keeping what it had.")
    }
    status = .off
    return transcript
  }

  private func markFailed(_ reason: String) {
    guard isActive else { return }
    session?.fail(reason)
    status = .failed(reason)
    Log.error(.transcription, "Live draft stopped: \(reason)")
  }
}

/// The draft text, in its own observable object.
///
/// The menu observes the store for the on/off toggle, and text arriving every
/// few seconds would rebuild the menu, which closes it under the pointer.
/// Only the panel observes this.
@MainActor
final class LiveDraft: ObservableObject {
  @Published fileprivate(set) var transcript = LiveTranscript()
}
