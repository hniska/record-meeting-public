import Foundation

extension URL {
  /// True when two files belong to one recording: the audio, the final
  /// transcript and the draft all do. They all map to one notes file, which
  /// is what makes this safe.
  public func isSameRecording(as other: URL) -> Bool {
    notesURL.standardizedFileURL.path == other.notesURL.standardizedFileURL.path
  }
}
