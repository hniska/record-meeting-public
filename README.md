# record-meeting

Record mic + system audio from meetings and get speaker-diarized transcripts.

## macOS menu-bar app

The easiest way to use this on macOS is the native menu-bar app.

**Build from source** (Apple Silicon, macOS 14.2 or later):

```bash
./macos/install.sh --with-app
open macos/app/build/RecordMeeting.app
```

![A meeting in the Recordings window: the transcript with speaker names and timestamps](docs/screenshots/transcript.png)

| Notes | Highlights | Speakers |
|---|---|---|
| ![Meeting notes written by Claude Code](docs/screenshots/notes.png) | ![Decisions, actions and risks found in the meeting](docs/screenshots/highlights.png) | ![Talk time per speaker](docs/screenshots/speakers.png) |

<img src="docs/screenshots/welcome.png" width="360" alt="The welcome window shows where the menu bar icon is">

The screenshots use made-up meetings. `scripts/screenshots/take-screenshots.sh` makes them again.

**Features:**
- Menu-bar icon - click to start/stop recording
- Global hotkey `⌃⌥⌘R` works from any app
- Records mic + system audio without ffmpeg or any external tools
- Transcribes via AssemblyAI with speaker diarization
- AssemblyAI key stored in macOS Keychain (prompted on first use)
- Recordings saved to `~/Recordings/` as `.m4a`, transcripts as `.diarized.txt`
- One window for all meetings: search, transcript, notes, highlights, talk time per speaker, and a player that jumps to a timestamp
- Optional live draft transcript on your Mac while you record (Parakeet on Core ML, no cloud)
- macOS permissions (microphone, screen & audio recording) attach to the signed app bundle

**Requirements:** macOS 14.2 (Sonoma) or later, Xcode Command Line Tools

```bash
xcode-select --install
```

### Use the transcript with AI

- **Continue in Claude or ChatGPT.** One click opens the Claude or ChatGPT desktop app with the transcript file attached and your prompt in the message box. Check the attachment, then send. If the app is not installed, the website opens and the prompt and the transcript go on the clipboard.
- **Copy Transcript + Instructions** (in the same menu). Puts the prompt and the transcript on the clipboard, for any other chat tool.
- **Meeting notes with Claude Code (optional).** If the `claude` CLI is installed and signed in, **Generate Notes** on the Notes tab (or a setting, after each transcript) writes `meeting_x.notes.md` beside the recording. It uses your own Claude subscription; no extra API key. The call has no tools, no MCP servers and no `CLAUDE.md`, so the notes depend only on the prompt.
- **While you record (optional).** Rolling notes, or highlights: decisions, actions, risks, blockers and questions. Each highlight must quote the transcript word for word, or the app drops it.

### Edit the prompts

All prompts are in **Settings › Advanced › Prompts**. Change them to get notes in your own format, language or level of detail. **Restore Default** goes back to the default text.

| Prompt | Used for | Placeholders |
|---|---|---|
| Copy for AI | Continue in Claude / ChatGPT, and Copy Transcript + Instructions | `{{TRANSCRIPT}}` |
| Meeting notes | The notes file that Claude Code writes after the meeting | `{{TRANSCRIPT}}` |
| Rolling notes | The notes that change during the recording | `{{SUMMARY}}`, `{{NEW}}` |
| Live cards | The highlights found during the recording | `{{CARDS}}`, `{{NEW}}` |
| Live cleanup | The Apple on-device model that adds punctuation to the live draft | `{{LANGUAGE}}`, `{{TEXT}}` |

The default notes prompt asks for: context, participants, an executive summary, the main topics, decisions, action items (a table with owner and deadline), open questions, dates, risks, and a list of corrected terms. It tells the model not to invent facts or names, and to write in the language of the meeting. Read the default prompts in [`PromptTemplate.swift`](macos/app/Sources/RecordMeetingCore/PromptTemplate.swift).

---

## Command-line usage

The bash scripts work on both macOS and Linux.

```bash
# Diarized transcript (default) - prompts for language
./record-meeting.sh

# Swedish, diarized
./record-meeting.sh -l sv

# English with custom filename
./record-meeting.sh -l en standup.mp3

# Plain Whisper (no speaker labels, cheaper)
./record-meeting.sh -D -l sv

# Record only, no transcription
./record-meeting.sh -n
```

Press `Ctrl+C` to stop.

### Output

- Audio: `~/Recordings/meeting_YYYYMMDD_HHMMSS.mp3`
- Diarized transcript: `~/Recordings/meeting_YYYYMMDD_HHMMSS.diarized.txt`
- Plain transcript: `~/Recordings/meeting_YYYYMMDD_HHMMSS.txt`

Diarized format: `[SPEAKER_A] HH:MM:SS  text` - map labels to names by reviewing the first few turns.

### Transcribe an existing recording

```bash
./diarize_remote.py -l sv meeting.mp3
./diarize_remote.py -l sv --speakers-expected 4 meeting.mp3
```

### Requirements

**macOS:**
- macOS 14.2 or later
- `brew install ffmpeg uv`

On first run, `record-meeting.sh` builds [audiotee](https://github.com/makeusabrew/audiotee) into `macos/.audiotee/` (~30s, one-time). This captures system audio via Apple's Core Audio process tap, no virtual loopback driver needed.

macOS permissions (microphone, screen & audio recording) are granted to the parent terminal app on first run. If the prompt doesn't appear, grant them in System Settings → Privacy & Security.

**Linux:**
- PipeWire or PulseAudio
- `ffmpeg`, `uv`

### Environment variables

```
ASSEMBLYAI_API_KEY=...   # diarized transcription (~$0.12/h)
OPENAI_API_KEY=...       # plain Whisper fallback (~$0.36/h)
```

### Selecting a non-default microphone (macOS CLI)

```bash
ffmpeg -f avfoundation -list_devices true -i ""   # list devices
MACOS_MIC_DEVICE=1 ./record-meeting.sh            # use device index 1
```

## Pricing

| Service | Cost |
|---------|------|
| AssemblyAI (diarized) | ~$0.12/h |
| OpenAI Whisper API | ~$0.36/h |
| faster-whisper (local) | free |
