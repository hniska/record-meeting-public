import Foundation

/// One meeting: an audio file and whatever companion files sit beside it.
///
/// The audio URL is the identity. Every companion file maps back to it
/// (`URLPaths`), so a transcript, a draft or notes always belong to exactly one
/// meeting, and an async result can be tied to the meeting it was started for
/// even when another recording has started since.
public struct Meeting: Identifiable, Hashable, Sendable {
  public let audioURL: URL
  public var hasTranscript = false
  public var hasLiveDraft = false
  public var hasNotes = false
  public var hasRollingNotes = false
  public var hasHighlights = false
  public var modified: Date = .distantPast
  /// The title the user gave this meeting, or nil.
  public var customTitle: String?

  public var id: URL { audioURL }

  public init(audioURL: URL) {
    self.audioURL = audioURL
  }

  /// Reads which companion files exist now.
  public static func discover(_ audioURL: URL) -> Meeting {
    let fm = FileManager.default
    var meeting = Meeting(audioURL: audioURL)
    meeting.hasTranscript = fm.fileExists(atPath: audioURL.diarizedTranscriptURL.path)
    meeting.hasLiveDraft = fm.fileExists(atPath: audioURL.liveTranscriptURL.path)
    meeting.hasNotes = fm.fileExists(atPath: audioURL.notesURL.path)
    meeting.hasRollingNotes = fm.fileExists(atPath: audioURL.rollingNotesURL.path)
    meeting.hasHighlights = fm.fileExists(atPath: audioURL.cardsURL.path)
    meeting.modified =
      (try? audioURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
      ?? .distantPast
    meeting.customTitle = MeetingTitle.read(for: audioURL)
    return meeting
  }

  /// The title the user gave the meeting, or else `dateTitle`.
  public func title(now: Date = Date(), calendar: Calendar = .current) -> String {
    customTitle ?? dateTitle(now: now, calendar: calendar)
  }

  /// "Today 10:30" for a recording the app made, the file name otherwise.
  public func dateTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
    let stem = audioURL.deletingPathExtension().lastPathComponent
    return RecordingName.display(stem: stem, now: now, calendar: calendar) ?? stem
  }

  /// The recording date as `yyyy-MM-dd`, for search, or nil for a file the
  /// app did not name.
  fileprivate func isoDate() -> String? {
    let stem = audioURL.deletingPathExtension().lastPathComponent
    guard stem.hasPrefix("meeting_"), stem.count >= "meeting_yyyyMMdd".count else { return nil }
    let digits = Array(stem.dropFirst("meeting_".count).prefix(8))
    guard digits.allSatisfy(\.isNumber) else { return nil }
    return "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6..<8]))"
  }
}

/// The meetings in a folder, newest first.
///
/// Like `RecentRecordings`, every call reads the folder, so a view that calls
/// this from its body always shows the folder as it is now.
public enum MeetingLibrary {
  public static func list(in directory: URL, max: Int? = nil) -> [Meeting] {
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return [] }
    // Rebuilt from `directory`, not taken from the listing: the listing can
    // resolve symlinks (`/var` -> `/private/var`), and then the same file
    // would have two identities and a status keyed by URL would miss it.
    let meetings = entries
      // The same test as Import Audio, so every file it takes gets a row.
      .filter(AudioFileTypes.accepts)
      .map { Meeting.discover(directory.appendingPathComponent($0.lastPathComponent)) }
      .sorted { $0.modified > $1.modified }
    return max.map { Array(meetings.prefix($0)) } ?? meetings
  }

  /// The meeting a file belongs to: its audio file, or any companion. Nil when
  /// no audio file for it exists in `directory`.
  public static func meeting(containing url: URL, in directory: URL) -> Meeting? {
    if AudioFileTypes.accepts(url),
      FileManager.default.fileExists(atPath: url.path)
    {
      return Meeting.discover(url)
    }
    let stem = url.notesURL.deletingPathExtension().deletingPathExtension().lastPathComponent
    for ext in AudioFileTypes.commonExtensions {
      let audio = directory.appendingPathComponent(stem).appendingPathExtension(ext)
      if FileManager.default.fileExists(atPath: audio.path) { return Meeting.discover(audio) }
    }
    return nil
  }

  /// The title of the meeting a file belongs to, for a message that names
  /// the meeting. The file name when no meeting is found.
  public static func displayTitle(forFile url: URL) -> String {
    meeting(containing: url, in: url.deletingLastPathComponent())?.title() ?? url.lastPathComponent
  }

  /// Puts meetings under date headings, in the order Mail and Notes use. The
  /// date in a recording's name is used when there is one, so a heading always
  /// agrees with the title under it. The order inside a section is the order
  /// given, and a section with no meetings is left out.
  public static func sections(
    _ meetings: [Meeting], now: Date = Date(), calendar: Calendar = .current
  ) -> [MeetingSection] {
    let parser = RecordingName.stampParser(calendar: calendar)
    let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
    var grouped: [MeetingSection.Period: [Meeting]] = [:]
    for meeting in meetings {
      let stem = meeting.audioURL.deletingPathExtension().lastPathComponent
      let date = RecordingName.date(stem: stem, parser: parser) ?? meeting.modified
      let period: MeetingSection.Period
      if date >= calendar.startOfDay(for: now) {
        period = .today
      } else if let yesterday, calendar.isDate(date, inSameDayAs: yesterday) {
        period = .yesterday
      } else if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
        period = .thisWeek
      } else {
        period = .earlier
      }
      grouped[period, default: []].append(meeting)
    }
    return MeetingSection.Period.allCases.compactMap { period in
      grouped[period].map { MeetingSection(period: period, meetings: $0) }
    }
  }

  /// Matches the title shown in the list, the date title, the file name, and
  /// the date written as `yyyy-MM-dd`. Case and diacritics do not matter.
  public static func filter(
    _ meetings: [Meeting], query: String, now: Date = Date(), calendar: Calendar = .current
  ) -> [Meeting] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return meetings }
    return meetings.filter { meeting in
      let haystacks = [
        meeting.title(now: now, calendar: calendar),
        meeting.dateTitle(now: now, calendar: calendar),
        meeting.audioURL.lastPathComponent,
        meeting.isoDate() ?? "",
      ]
      return haystacks.contains {
        $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      }
    }
  }
}

/// The meetings under one date heading in the recordings list.
public struct MeetingSection: Equatable, Sendable, Identifiable {
  enum Period: CaseIterable, Sendable {
    case today, yesterday, thisWeek, earlier
  }

  let period: Period
  public let meetings: [Meeting]

  public var id: String { title }

  public var title: String {
    switch period {
    case .today: return "Today"
    case .yesterday: return "Yesterday"
    case .thisWeek: return "This Week"
    case .earlier: return "Earlier"
    }
  }
}

/// What the app is doing right now, per meeting. The app fills this in from
/// its own state; `MeetingStatus.resolve` turns it into the label a row shows.
public struct MeetingActivity: Equatable, Sendable {
  public var recordingURL: URL?
  public var isPaused = false
  public var transcribingURL: URL?
  public var summarizingURL: URL?
  /// Something the user must act on, per meeting: a failed or skipped
  /// transcription. Keyed by audio URL, so a problem never shows on another
  /// meeting.
  public var problems: [URL: String] = [:]

  public init() {}
}

/// The state a meeting row shows, always as text, never only as a color.
public enum MeetingStatus: Equatable, Sendable {
  case recording
  case paused
  case transcribing
  case transcriptReady
  case audioSaved
  case needsAttention(String)

  public var title: String {
    switch self {
    case .recording: return "Recording"
    case .paused: return "Paused"
    case .transcribing: return "Transcribing"
    case .transcriptReady: return "Transcript ready"
    case .audioSaved: return "Audio saved"
    case .needsAttention: return "Needs attention"
    }
  }

  /// True for the state most meetings are in. A row shows no badge for it,
  /// so a row that needs a look stands out.
  public var isQuietInList: Bool { self == .transcriptReady }

  /// Live work wins over files on disk, and work in progress wins over an old
  /// problem: a retry that is running is not a failure.
  public static func resolve(_ meeting: Meeting, activity: MeetingActivity) -> MeetingStatus {
    let url = meeting.audioURL
    if activity.recordingURL == url { return activity.isPaused ? .paused : .recording }
    if activity.transcribingURL == url { return .transcribing }
    if let problem = activity.problems[url] { return .needsAttention(problem) }
    return meeting.hasTranscript ? .transcriptReady : .audioSaved
  }
}
