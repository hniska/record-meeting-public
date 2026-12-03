import Foundation

/// What the live tier does with the running draft while recording: nothing,
/// rolling prose notes, or structured cards. Read at the start of a
/// recording, and again whenever Settings changes it while a recording runs
/// - see `LiveTierSwitch` for what that change does to the running tiers.
public enum LiveNoteMode: String, CaseIterable, Sendable {
  case off
  case notes
  case cards

  public var title: String {
    switch self {
    case .off: return "Off"
    case .notes: return "Notes"
    // The stored value stays `cards`; only the name the user sees changed.
    case .cards: return "Highlights"
    }
  }
}

/// What to do with the two live tiers (notes, cards) when the "While
/// recording" mode changes during a recording.
///
/// Pure, so the rule is pinned by a test rather than buried in a Settings
/// callback: nothing happens without a recording (the next one reads the
/// mode when it starts) or without a live draft (there is nothing for a
/// tier to read), and nothing happens when the requested tier already runs,
/// because restarting it would throw its notes or deck away. Otherwise the
/// running tier stops and the requested one starts.
public struct LiveTierSwitch: Equatable, Sendable {
  /// The tier to stop, or nil when nothing was running.
  public var stop: LiveNoteMode?
  /// The tier to start, or nil when the new mode is off.
  public var start: LiveNoteMode?

  public init(stop: LiveNoteMode?, start: LiveNoteMode?) {
    self.stop = stop
    self.start = start
  }

  /// Nil means there is nothing to do.
  public static func plan(
    running: LiveNoteMode, requested: LiveNoteMode, isRecording: Bool, hasLiveDraft: Bool
  ) -> LiveTierSwitch? {
    guard isRecording, hasLiveDraft, running != requested else { return nil }
    return LiveTierSwitch(
      stop: running == .off ? nil : running,
      start: requested == .off ? nil : requested)
  }
}

/// Settings for the Claude Code notes: which model, where the CLI is, and
/// whether the app may spend subscription usage on its own.
///
/// Both switches default to off. Summarizing costs the user's Claude quota, so
/// nothing leaves the machine until they ask for it. Like `LivePreferences`
/// this takes the store as an argument so tests use their own suite.
public enum SummaryPreferences {
  public static let defaultModel = "sonnet"
  public static let defaultRollingInterval: TimeInterval = 120
  /// Below 30 s a meeting would spawn calls faster than they finish; above
  /// 30 min the notes stop being live.
  public static let rollingIntervalRange: ClosedRange<TimeInterval> = 30...1800

  private enum Key {
    static let autoSummarize = "summarizeAfterTranscription"
    static let rollingNotes = "rollingNotesWhileRecording"
    static let liveNoteMode = "liveNoteMode"
    static let model = "claudeCodeModel"
    static let cliPath = "claudeCodePath"
    static let rollingInterval = "rollingNotesInterval"
  }

  // MARK: - Summarize after transcription

  public static func autoSummarize(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: Key.autoSummarize)
  }

  public static func setAutoSummarize(_ on: Bool, in defaults: UserDefaults = .standard) {
    defaults.set(on, forKey: Key.autoSummarize)
  }

  // MARK: - Live note mode while recording (off / notes / cards)

  /// The new `liveNoteMode` key wins whenever it has been written, even to
  /// `.off` - the migration from the old `rollingNotesWhileRecording` bool is
  /// one-way. When the new key has never been written, a true old bool reads
  /// as `.notes` (what it always meant); otherwise `.off`. An unrecognised
  /// stored string also reads as `.off`.
  public static func liveNoteMode(_ defaults: UserDefaults = .standard) -> LiveNoteMode {
    if let stored = defaults.string(forKey: Key.liveNoteMode) {
      return LiveNoteMode(rawValue: stored) ?? .off
    }
    return defaults.bool(forKey: Key.rollingNotes) ? .notes : .off
  }

  public static func setLiveNoteMode(_ mode: LiveNoteMode, in defaults: UserDefaults = .standard) {
    defaults.set(mode.rawValue, forKey: Key.liveNoteMode)
  }

  // MARK: - Rolling notes while recording
  //
  // Kept for existing call sites; both now read and write through
  // `liveNoteMode` so old and new callers agree.

  public static func rollingNotes(_ defaults: UserDefaults = .standard) -> Bool {
    liveNoteMode(defaults) == .notes
  }

  public static func setRollingNotes(_ on: Bool, in defaults: UserDefaults = .standard) {
    setLiveNoteMode(on ? .notes : .off, in: defaults)
  }

  public static func rollingInterval(_ defaults: UserDefaults = .standard) -> TimeInterval {
    let stored = defaults.double(forKey: Key.rollingInterval)
    guard stored > 0 else { return defaultRollingInterval }
    return min(max(stored, rollingIntervalRange.lowerBound), rollingIntervalRange.upperBound)
  }

  public static func setRollingInterval(
    _ seconds: TimeInterval, in defaults: UserDefaults = .standard
  ) {
    defaults.set(seconds, forKey: Key.rollingInterval)
  }

  // MARK: - Which CLI, which model

  public static func model(_ defaults: UserDefaults = .standard) -> String {
    let stored = defaults.string(forKey: Key.model)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let stored, !stored.isEmpty else { return defaultModel }
    return stored
  }

  public static func setModel(_ model: String, in defaults: UserDefaults = .standard) {
    let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      defaults.removeObject(forKey: Key.model)
    } else {
      defaults.set(trimmed, forKey: Key.model)
    }
  }

  /// nil means auto-detect. A blank field is the same as never having set one.
  public static func cliPath(_ defaults: UserDefaults = .standard) -> String? {
    let stored = defaults.string(forKey: Key.cliPath)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let stored, !stored.isEmpty else { return nil }
    return stored
  }

  public static func setCLIPath(_ path: String?, in defaults: UserDefaults = .standard) {
    let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty {
      defaults.removeObject(forKey: Key.cliPath)
    } else {
      defaults.set(trimmed, forKey: Key.cliPath)
    }
  }
}

/// Works out what to send on the next rolling-notes tick.
///
/// Pure, so the "is this worth a turn?" rule is pinned by a test rather than
/// buried in a timer callback.
public enum RollingDelta {
  /// The text added since `marker` characters, or nil when there is not
  /// enough of it to justify a call. A `marker` past the end means the draft
  /// restarted, so we start over rather than trusting a stale offset.
  public static func newText(
    in transcript: String, since marker: Int, minimumCharacters: Int
  ) -> String? {
    let start = (marker < 0 || marker > transcript.count) ? 0 : marker
    let tail = String(transcript.dropFirst(start))
    let meaningful = tail.trimmingCharacters(in: .whitespacesAndNewlines)
    guard meaningful.count >= minimumCharacters, !meaningful.isEmpty else { return nil }
    return tail
  }
}

/// Works out what to send on the next live-cards tick. Segment-based rather
/// than character-based (see the plan's "Windows are segment-based"
/// decision): the marker is a count of confirmed segments already sent, so a
/// window is always whole segments and every evidence line is a whole line.
public enum SegmentWindow {
  /// How many already-sent segments are carried into the next window, so an
  /// item near a boundary can be re-derived and confirmed.
  public static let overlap = 4

  public struct Window: Equatable, Sendable {
    public var segments: [LiveSegment]
    public var nextMarker: Int

    public init(segments: [LiveSegment], nextMarker: Int) {
      self.segments = segments
      self.nextMarker = nextMarker
    }
  }

  /// Unsent confirmed segments plus the last `overlap` already-sent ones.
  /// Nil when the unsent text is under `minimumCharacters`. A marker past
  /// the end (the draft restarted) is treated as 0, not an empty range.
  public static func next(
    in segments: [LiveSegment], sent marker: Int, overlap: Int = overlap,
    minimumCharacters: Int
  ) -> Window? {
    let confirmed = segments.filter(\.isConfirmed)
    let start = (marker < 0 || marker > confirmed.count) ? 0 : marker
    let unsent = Array(confirmed[start...])
    let meaningful = text(of: unsent).trimmingCharacters(in: .whitespacesAndNewlines)
    guard meaningful.count >= minimumCharacters, !meaningful.isEmpty else { return nil }

    let overlapStart = max(0, start - overlap)
    let windowSegments = Array(confirmed[overlapStart...])
    return Window(segments: windowSegments, nextMarker: confirmed.count)
  }

  /// `[YOU] HH:MM:SS  text` lines, the same shape as `LiveTranscript.fileText()`.
  public static func text(of segments: [LiveSegment]) -> String {
    LiveTranscript(segments: segments).fileText()
  }
}
