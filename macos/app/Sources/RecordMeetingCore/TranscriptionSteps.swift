import Foundation

/// The status text of a transcription. One definition, so the code that writes
/// a status and the code that reads it cannot become different.
public enum TranscriptionStatusText {
  public static let uploading = "Uploading…"
  public static let requesting = "Requesting transcription…"
  public static let queued = "Queued at AssemblyAI…"
  public static let transcribing = "Transcribing…"
  public static let done = "Done"
  public static let writingNotes = "Writing notes…"
}

/// Shows a transcription as named steps, so the user can see how far it is.
public enum TranscriptionSteps {
  /// `writesNotes`: automatic notes are on, so notes are one more step.
  /// A status with no known step is shown as it is.
  public static func text(status: String?, writesNotes: Bool) -> String {
    let total = writesNotes ? 3 : 2
    func step(_ number: Int, _ name: String) -> String { "Step \(number) of \(total): \(name)" }
    switch status {
    case nil: return step(1, "Starting")
    case TranscriptionStatusText.uploading: return step(1, "Uploading")
    case TranscriptionStatusText.requesting, TranscriptionStatusText.transcribing,
      TranscriptionStatusText.done:
      return step(2, "Transcribing")
    case TranscriptionStatusText.queued: return step(2, "Transcribing (in the queue)")
    case TranscriptionStatusText.writingNotes: return step(total, "Writing notes")
    case let status?: return status
    }
  }
}
