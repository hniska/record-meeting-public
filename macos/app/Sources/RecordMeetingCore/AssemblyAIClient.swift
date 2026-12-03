import Foundation

/// Native AssemblyAI client: upload -> request -> poll -> format.
/// Writes a `[SPEAKER_X] HH:MM:SS  text` transcript matching diarize_remote.py output.
public final class AssemblyAIClient {
  private let apiKey: String
  private let session: URLSession
  private let base = URL(string: "https://api.assemblyai.com")!

  public init(apiKey: String, session: URLSession? = nil) {
    self.apiKey = apiKey
    if let session {
      self.session = session
    } else {
      // Tolerate slow uploads/polls: the default 60s per-request timeout can
      // abort a large recording upload on a flaky connection.
      let config = URLSessionConfiguration.default
      config.timeoutIntervalForRequest = 300
      config.timeoutIntervalForResource = 3600
      self.session = URLSession(configuration: config)
    }
  }

  public func transcribe(
    audioURL: URL,
    language: String?,
    outputURL: URL,
    progress: @escaping (String) -> Void
  ) async throws {
    Log.info(.transcription, "Starting transcription of \(audioURL.lastPathComponent) (language: \(language ?? "auto"))")
    progress(TranscriptionStatusText.uploading)
    let uploadURL = try await uploadAudio(audioURL: audioURL)

    progress(TranscriptionStatusText.requesting)
    let transcriptID = try await requestTranscript(audioURL: uploadURL, language: language)
    Log.info(.transcription, "Transcript requested, id=\(transcriptID)")

    progress(TranscriptionStatusText.transcribing)
    let result = try await pollTranscript(id: transcriptID, progress: progress)

    let formatted = format(result: result)
    try formatted.write(to: outputURL, atomically: true, encoding: .utf8)
    Log.info(.transcription, "Transcript written to \(outputURL.lastPathComponent)")
    writeTiming(result: result, outputURL: outputURL)
    progress(TranscriptionStatusText.done)
  }

  // MARK: - HTTP

  private func uploadAudio(audioURL: URL) async throws -> String {
    var req = URLRequest(url: base.appendingPathComponent("/v2/upload"))
    req.httpMethod = "POST"
    req.setValue(apiKey, forHTTPHeaderField: "authorization")
    req.setValue("application/octet-stream", forHTTPHeaderField: "content-type")

    let size = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? Int) ?? nil
    Log.info(.transcription, "Uploading \(audioURL.lastPathComponent) (\(size.map { "\($0 / 1024) KB" } ?? "unknown size"))")

    let (data, response) = try await session.upload(for: req, fromFile: audioURL)
    try ensureOK(response: response, data: data, method: "POST", path: "/v2/upload")

    struct UploadResponse: Decodable { let upload_url: String }
    let decoded = try JSONDecoder().decode(UploadResponse.self, from: data)
    return decoded.upload_url
  }

  /// Speech models in priority order. AssemblyAI requires a non-empty
  /// `speech_models` list on every transcript request (no server-side default).
  /// Universal-3.5 Pro covers 18 languages, Swedish among them, and produces
  /// the transcript and the speaker changes in one pass instead of diarizing
  /// afterwards. The API auto-falls-back to Universal-2 for any other language.
  public static let speechModels = ["universal-3-5-pro", "universal-2"]

  /// Builds the `POST /v2/transcript` JSON body. Pure + static so it can be
  /// unit-tested without a network round-trip.
  public static func transcriptRequestBody(audioURL: String, language: String?) -> [String: Any] {
    var body: [String: Any] = [
      "audio_url": audioURL,
      "speaker_labels": true,
      "speech_models": speechModels,
    ]
    if let language {
      body["language_code"] = language
    } else {
      // No explicit language → enable detection. Without this flag an absent
      // language_code silently defaults to English (en_us), so "Auto-detect"
      // would mis-transcribe non-English meetings.
      body["language_detection"] = true
    }
    return body
  }

  private func requestTranscript(audioURL: String, language: String?) async throws -> String {
    let body = Self.transcriptRequestBody(audioURL: audioURL, language: language)

    var req = URLRequest(url: base.appendingPathComponent("/v2/transcript"))
    req.httpMethod = "POST"
    req.setValue(apiKey, forHTTPHeaderField: "authorization")
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await session.data(for: req)
    try ensureOK(response: response, data: data, method: "POST", path: "/v2/transcript")

    struct TranscriptResponse: Decodable { let id: String }
    return try JSONDecoder().decode(TranscriptResponse.self, from: data).id
  }

  private func pollTranscript(id: String, progress: (String) -> Void) async throws -> TranscriptResult {
    let url = base.appendingPathComponent("/v2/transcript/\(id)")
    let deadline = Date().addingTimeInterval(1800)  // 30-minute safety cap
    while true {
      var req = URLRequest(url: url)
      req.setValue(apiKey, forHTTPHeaderField: "authorization")
      let (data, response) = try await session.data(for: req)
      try ensureOK(response: response, data: data, method: "GET", path: "/v2/transcript/\(id)")
      let decoded = try JSONDecoder().decode(TranscriptResult.self, from: data)
      switch decoded.status {
      case "completed":
        return decoded
      case "error":
        let message = decoded.error ?? "Unknown AssemblyAI error"
        Log.error(.transcription, "AssemblyAI returned error status for \(id): \(message)")
        throw NSError(
          domain: "AssemblyAI",
          code: 0,
          userInfo: [NSLocalizedDescriptionKey: message]
        )
      case "queued":
        progress(TranscriptionStatusText.queued)
      case "processing":
        progress(TranscriptionStatusText.transcribing)
      default:
        Log.notice(.transcription, "Unexpected status for \(id): \(decoded.status)")
        progress("Status: \(decoded.status)")
      }
      if Date() >= deadline {
        Log.error(.transcription, "Transcription \(id) timed out after 30 minutes")
        throw NSError(
          domain: "AssemblyAI",
          code: -1,
          userInfo: [NSLocalizedDescriptionKey: "Transcription timed out after 30 minutes"]
        )
      }
      try await Task.sleep(nanoseconds: 3_000_000_000)
    }
  }

  private func ensureOK(response: URLResponse, data: Data, method: String, path: String) throws {
    guard let http = response as? HTTPURLResponse else {
      Log.error(.network, "\(method) \(path) -> non-HTTP response")
      throw NSError(domain: "AssemblyAI", code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Unexpected non-HTTP response from AssemblyAI"])
    }
    guard (200..<300).contains(http.statusCode) else {
      let body = String(data: data, encoding: .utf8) ?? ""
      let detail = "HTTP \(http.statusCode): \(body.prefix(200))"
      Log.error(.network, "\(method) \(path) -> \(detail)")
      throw NSError(
        domain: "AssemblyAI",
        code: http.statusCode,
        userInfo: [NSLocalizedDescriptionKey: detail]
      )
    }
    Log.info(.network, "\(method) \(path) -> \(http.statusCode)")
  }

  // MARK: - Formatting

  private func format(result: TranscriptResult) -> String {
    guard let utterances = result.utterances, !utterances.isEmpty else {
      return (result.text ?? "") + "\n"
    }
    let lines = utterances.map { u -> String in
      "[SPEAKER_\(u.speaker)] \(formatTimestamp(ms: u.start))  \(u.text)"
    }
    return lines.joined(separator: "\n") + "\n"
  }

  /// Writes `.utterances.json` beside the transcript. The transcript is the
  /// result that matters, so a failure here is logged and not thrown.
  private func writeTiming(result: TranscriptResult, outputURL: URL) {
    guard let utterances = result.utterances, !utterances.isEmpty else { return }
    let timed = utterances.map {
      TimedUtterance(speaker: $0.speaker, start: $0.start, end: $0.end, text: $0.text)
    }
    let url = outputURL.utterancesURL
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(timed).write(to: url, options: .atomic)
    } catch {
      Log.error(.transcription, "Could not write \(url.lastPathComponent): \(error.localizedDescription)")
    }
  }

  private func formatTimestamp(ms: Int) -> String {
    let secs = ms / 1000
    let h = secs / 3600
    let m = (secs % 3600) / 60
    let s = secs % 60
    return String(format: "%02d:%02d:%02d", h, m, s)
  }
}

private struct TranscriptResult: Decodable {
  let status: String
  let text: String?
  let error: String?
  let utterances: [Utterance]?

  struct Utterance: Decodable {
    let speaker: String
    let start: Int
    let end: Int?
    let text: String
  }
}
