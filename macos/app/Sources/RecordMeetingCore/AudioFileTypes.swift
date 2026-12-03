import Foundation
import UniformTypeIdentifiers

/// The files Import Audio accepts. The open panel and a drop on the
/// Recordings window use this one list.
public enum AudioFileTypes {
  public static let allowed: [UTType] = [.mpeg4Audio, .mp3, .wav, .audio]

  /// The file extensions to try when only the name of a recording is known,
  /// in order of preference. The first three are what the app itself meets
  /// most often.
  public static let commonExtensions = [
    "m4a", "mp3", "wav", "aac", "flac", "aif", "aiff", "caf", "ogg", "opus",
  ]

  public static func accepts(_ url: URL) -> Bool {
    guard url.isFileURL,
      let type = UTType(filenameExtension: url.pathExtension.lowercased())
    else { return false }
    return allowed.contains { type.conforms(to: $0) }
  }

  /// Import Audio takes one file, so a drop of many takes the first audio file.
  public static func firstAccepted(in urls: [URL]) -> URL? {
    urls.first(where: accepts)
  }
}
