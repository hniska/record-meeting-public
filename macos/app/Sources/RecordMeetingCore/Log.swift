import Foundation
import os

/// Logical area a log line belongs to. Maps to an os.Logger category and is
/// printed in the file sink as `[category]`.
public enum LogCategory: String {
  case app
  case recording
  case transcription
  case network
  case audio
  case summary
}

/// App-wide logger. Every call both:
///   1. emits to Apple's unified log (`os.Logger`), visible via Console.app or
///      `log stream --predicate 'subsystem == "se.niska.RecordMeeting"'`, and
///   2. appends a human-readable line to a rotating file at
///      `~/Library/Logs/RecordMeeting/RecordMeeting.log` (surfaced via the
///      "Open log" menu item).
///
/// All file I/O is funneled through one serial queue, so call sites are safe
/// to invoke from any thread (URLSession continuations, the audio path) and
/// never block one another. Timestamp formatting also happens on that queue,
/// keeping the shared `DateFormatter` single-threaded.
public enum Log {
  private static let subsystem = "se.niska.RecordMeeting"
  private static let queue = DispatchQueue(label: "se.niska.RecordMeeting.log")

  /// Cached file handle for the active log file, opened lazily and reused
  /// across writes. Only ever touched on `queue`.
  private static var handle: FileHandle?
  /// URL the cached `handle` was opened for; used to detect `directoryOverride`
  /// changes (mainly in tests) so we reopen instead of writing to a stale file.
  /// Only ever touched on `queue`.
  private static var handleURL: URL?
  /// Running byte count written to `handle` since it was opened; used to avoid
  /// stat-ing the file on every write. Only ever touched on `queue`.
  private static var currentSize: Int = 0

  /// Default rotation threshold (~5 MB). Kept separate so tests can restore it.
  public static let defaultMaxFileSize = 5_000_000
  /// Rotate the active log once it reaches this many bytes. Overridable in tests.
  public static var maxFileSize = defaultMaxFileSize
  /// Overrides the log directory (tests point this at a temp dir). `nil` ⇒
  /// `~/Library/Logs/RecordMeeting`.
  public static var directoryOverride: URL?

  public static var directory: URL {
    directoryOverride ?? FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/RecordMeeting", isDirectory: true)
  }

  /// The active log file. Exposed for the "Open log" / "Reveal in Finder" menu items.
  public static var fileURL: URL { directory.appendingPathComponent("RecordMeeting.log") }

  public static func info(_ category: LogCategory, _ message: String) {
    emit(level: .info, category: category, message: message)
  }

  public static func notice(_ category: LogCategory, _ message: String) {
    emit(level: .notice, category: category, message: message)
  }

  public static func error(_ category: LogCategory, _ message: String) {
    emit(level: .error, category: category, message: message)
  }

  /// Block until all queued writes have been flushed to disk (used by tests).
  public static func flush() {
    queue.sync {}
  }

  // MARK: - Internals

  private enum Level: String {
    case info = "INFO"
    case notice = "NOTICE"
    case error = "ERROR"
  }

  private static func emit(level: Level, category: LogCategory, message: String) {
    let logger = Logger(subsystem: subsystem, category: category.rawValue)
    switch level {
    case .error:
      logger.error("\(message, privacy: .public)")
    case .notice:
      logger.notice("\(message, privacy: .public)")
    case .info:
      logger.info("\(message, privacy: .public)")
    }
    queue.async {
      let line = "\(timestamp()) [\(category.rawValue)] \(level.rawValue) \(message)\n"
      write(line)
    }
  }

  /// Must run on `queue`.
  private static func write(_ line: String) {
    let url = fileURL
    if handle == nil || handleURL != url {
      openHandle(at: url)
    }

    if currentSize >= maxFileSize {
      handle?.closeFile()
      handle = nil
      rotate()
      openHandle(at: url)
    }

    let data = Data(line.utf8)
    if let handle {
      handle.write(data)
      currentSize += data.count
    } else {
      try? data.write(to: url)
      currentSize = data.count
    }
  }

  /// Must run on `queue`. Opens (creating if necessary) the log file at `url`,
  /// caching the handle and seeding `currentSize` from its current length.
  private static func openHandle(at url: URL) {
    let fm = FileManager.default
    try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    if !fm.fileExists(atPath: url.path) {
      fm.createFile(atPath: url.path, contents: nil)
    }
    let opened = try? FileHandle(forWritingTo: url)
    opened?.seekToEndOfFile()
    currentSize = Int(opened?.offsetInFile ?? 0)
    handle = opened
    handleURL = url
  }

  /// Must run on `queue`. Keeps one previous file (`RecordMeeting.log.1`).
  private static func rotate() {
    let fm = FileManager.default
    let rotated = directory.appendingPathComponent("RecordMeeting.log.1")
    try? fm.removeItem(at: rotated)
    try? fm.moveItem(at: fileURL, to: rotated)
  }

  private static let formatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
  }()

  /// Must run on `queue` (DateFormatter is not thread-safe).
  private static func timestamp() -> String {
    formatter.string(from: Date())
  }
}
