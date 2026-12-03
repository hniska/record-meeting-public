import Foundation

extension URL {
  /// Path of the diarized transcript that corresponds to an audio file.
  /// Works for any source path (live recordings or an existing file the user
  /// picks), e.g. `meeting_x.m4a` → `meeting_x.diarized.txt`.
  public var diarizedTranscriptURL: URL {
    deletingPathExtension().appendingPathExtension("diarized.txt")
  }

  /// Path of the live draft transcript for an audio file, e.g.
  /// `meeting_x.m4a` -> `meeting_x.live.txt`. Kept separate from
  /// `diarizedTranscriptURL` so the accurate pass never overwrites the draft.
  public var liveTranscriptURL: URL {
    deletingPathExtension().appendingPathExtension("live.txt")
  }

  /// Path of the untouched draft, written beside `.live.txt` only when
  /// cleanup ran, e.g. `meeting_x.m4a` -> `meeting_x.live.raw.txt`.
  /// `RecordingFiles.all(for:)` already matches on the stem plus a dot, so
  /// Delete sweeps it up with no change there.
  public var liveRawTranscriptURL: URL {
    deletingPathExtension().appendingPathExtension("live.raw.txt")
  }

  /// Path of the Claude Code meeting notes for a recording, e.g.
  /// `meeting_x.m4a` -> `meeting_x.notes.md`. Audio, `.diarized.txt`,
  /// `.live.txt` and `.cards.json` all map to the same file, so one recording
  /// has one set of notes no matter which of them the user started from.
  public var notesURL: URL {
    recordingBase.appendingPathExtension("notes.md")
  }

  /// Path of the live cards written while recording, e.g.
  /// `meeting_x.m4a` -> `meeting_x.cards.json`. Same rule as `notesURL`: every
  /// companion file of a recording maps to the one cards file.
  public var cardsURL: URL {
    recordingBase.appendingPathExtension("cards.json")
  }

  /// Path of the per-utterance timing AssemblyAI returned, e.g.
  /// `meeting_x.m4a` -> `meeting_x.utterances.json`. `.diarized.txt` keeps
  /// only start times; this file keeps the end times too, for talk-time stats.
  public var utterancesURL: URL {
    recordingBase.appendingPathExtension("utterances.json")
  }

  /// Path of the rolling notes written while recording, e.g.
  /// `meeting_x.m4a` -> `meeting_x.rolling-notes.md`. Saved when the recording
  /// stops, so the notes outlive the session that wrote them. Kept apart from
  /// `notesURL`, which holds the notes written from the final transcript.
  public var rollingNotesURL: URL {
    recordingBase.appendingPathExtension("rolling-notes.md")
  }

  /// Path of the title the user gave a meeting, e.g.
  /// `meeting_x.m4a` -> `meeting_x.title.txt`.
  public var titleURL: URL {
    recordingBase.appendingPathExtension("title.txt")
  }

  /// Inner extensions that name a companion file rather than the recording.
  /// `RecordingFiles` keeps the same list for sweeping a folder.
  static let companionKinds: Set<String> = [
    "diarized", "live", "notes", "cards", "utterances", "rolling-notes", "title",
  ]

  /// The recording's name without any extension: `meeting_x` for the audio
  /// and for every companion file. Strips the inner `.diarized` / `.live` /
  /// `.notes` / `.cards` / `.utterances` too, so re-mapping is a no-op rather than piling
  /// extensions up.
  private var recordingBase: URL {
    var base = deletingPathExtension()
    if Self.companionKinds.contains(base.pathExtension) {
      base = base.deletingPathExtension()
    }
    return base
  }

  /// For a transcript URL like `meeting_x.diarized.txt`, the candidate sibling
  /// audio URLs in preference order. Pure path math, no FS access.
  public var candidateAudioURLs: [URL] {
    // Strip ".txt" then ".diarized" to recover the base name.
    let base = deletingPathExtension().deletingPathExtension()
    return AudioFileTypes.commonExtensions.map { base.appendingPathExtension($0) }
  }
}
