<h1 align="center">RecordMeeting</h1>

<p align="center"><strong>Record. Transcribe. Understand.</strong></p>

<p align="center">
  A macOS menu bar app that records your microphone and the sound of the call,<br>
  makes a transcript with a name for each speaker, and writes meeting notes with AI.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.2%2B-000000?logo=apple" alt="macOS 14.2 or later">
  <img src="https://img.shields.io/badge/Apple_Silicon-arm64-555555" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/CLI-macOS%20%7C%20Linux-555555" alt="CLI for macOS and Linux">
  <img src="https://img.shields.io/badge/License-MIT-2ea44f" alt="MIT License">
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#features">Features</a> ·
  <a href="#ai-integrations">AI</a> ·
  <a href="#privacy-and-data">Privacy</a> ·
  <a href="#command-line-usage">CLI</a> ·
  <a href="#pricing">Pricing</a>
</p>

<p align="center">
  <img src="docs/screenshots/transcript.png" width="900" alt="A meeting in the Recordings window: the transcript with speaker names and timestamps">
</p>

## Features

**Recording.** Click the menu bar icon or press `⌃⌥⌘R` in any app. RecordMeeting records your microphone and the sound of the other apps (the call) into one file. It needs no loopback driver and no ffmpeg. If you connect a headset during the meeting, the recording follows it. The app tells you when the microphone stops, records silence, or records speech too quietly.

**Transcripts with speaker names.** AssemblyAI makes the transcript and finds who speaks when. Give each speaker a name once. Click a timestamp to hear that part of the meeting. Search all meetings by title, file name or date. If the language was wrong, use Transcribe Again.

**Notes and highlights with AI.** Claude Code writes meeting notes: a summary, decisions, action items with owner and deadline, open questions and risks. During the recording it can show rolling notes or highlights. You can edit all the prompts.

**Continue in Claude or ChatGPT.** One click opens the chat app with the transcript attached and your prompt ready.

**Live draft on your Mac (optional).** A draft transcript while you record, made on your Mac by Parakeet on Core ML. The Apple on-device model can add punctuation to it. Nothing goes to the cloud.

**One window for all meetings.** The meeting list, the transcript, the notes, the highlights, talk time per speaker, and a player. Import an audio file from another source, or move a meeting with all its files to the Trash.

## Screenshots

<p align="center">
  <img src="docs/screenshots/notes.png" width="800" alt="Meeting notes written by Claude Code">
  <br><em>Notes: Claude Code writes them from the transcript, with the prompt you choose.</em>
</p>

<p align="center">
  <img src="docs/screenshots/highlights.png" width="800" alt="Decisions, actions and risks found in the meeting">
  <br><em>Highlights: blockers, decisions, actions and risks. Click one to hear where it was said.</em>
</p>

<p align="center">
  <img src="docs/screenshots/speakers.png" width="800" alt="Talk time per speaker">
  <br><em>Speakers: talk time, share and turns for each person.</em>
</p>

<p align="center">
  <img src="docs/screenshots/welcome.png" width="360" alt="The welcome window shows where the menu bar icon is">
  <br><em>The app has no Dock icon. The welcome window shows where to find it.</em>
</p>

## Quick start

You need macOS 14.2 (Sonoma) or later, a Mac with Apple Silicon, and the Xcode Command Line Tools:

```bash
xcode-select --install
```

**Build from source:**

```bash
git clone https://github.com/hniska/record-meeting-public.git record-meeting
cd record-meeting
./macos/install.sh --with-app
open macos/app/build/RecordMeeting.app
```

Then:

1. Find the icon in the menu bar. The welcome window shows where it is.
2. Start a recording. macOS asks for **Microphone** and **Screen & System Audio Recording**. The permissions attach to the signed app.
3. Stop the recording. The first time, the app asks for your [AssemblyAI](https://www.assemblyai.com) API key and keeps it in the macOS Keychain.
4. Open the meeting from the menu. Recordings are in `~/Recordings`.

## How it works

```mermaid
flowchart LR
    A["Microphone + call audio"] --> B["meeting_x.m4a<br>~/Recordings"]
    B -->|upload| C["AssemblyAI"]
    C --> D["meeting_x.diarized.txt<br>speakers + timestamps"]
    D --> E["Claude Code<br>notes + highlights"]
    D --> F["Continue in<br>Claude or ChatGPT"]
    A -.->|optional, on the Mac| G["Live draft<br>Parakeet"]
```

Each meeting is a set of files with the same name in `~/Recordings`: the audio (`.m4a`), the transcript (`.diarized.txt`, lines of `[Speaker] HH:MM:SS  text`), the times of each turn (`.utterances.json`), and, when you use them, the notes (`.notes.md`), the highlights (`.cards.json`), the live draft (`.live.txt`) and your title (`.title.txt`).

## AI integrations

- **Continue in Claude or ChatGPT.** One click opens the Claude or ChatGPT desktop app with the transcript file attached and your prompt in the message box. Check the attachment, then send. If the app is not installed, the website opens and the prompt and the transcript go on the clipboard.
- **Copy Transcript + Instructions** (in the same menu). Puts the prompt and the transcript on the clipboard, for any other chat tool.
- **Meeting notes with Claude Code (optional).** If the `claude` CLI is installed and signed in, **Generate Notes** on the Notes tab (or a setting, after each transcript) writes `meeting_x.notes.md` beside the recording. It uses your own Claude subscription; no extra API key. The call has no tools, no MCP servers and no `CLAUDE.md`, so the notes depend only on the prompt.
- **While you record (optional).** Rolling notes, or highlights: decisions, actions, risks, blockers and questions. Each highlight must quote the transcript word for word, or the app drops it.

### Edit the prompts

All prompts are in **Settings › Advanced › Prompts**. Change them to get notes in your own format, language or level of detail. **Restore Default** goes back to the default text.

The default notes prompt asks for: context, participants, an executive summary, the main topics, decisions, action items (a table with owner and deadline), open questions, dates, risks, and a list of corrected terms. It tells the model not to invent facts or names, and to write in the language of the meeting.

<details>
<summary>The five prompts and their placeholders</summary>

| Prompt | Used for | Placeholders |
|---|---|---|
| Copy for AI | Continue in Claude / ChatGPT, and Copy Transcript + Instructions | `{{TRANSCRIPT}}` |
| Meeting notes | The notes file that Claude Code writes after the meeting | `{{TRANSCRIPT}}` |
| Rolling notes | The notes that change during the recording | `{{SUMMARY}}`, `{{NEW}}` |
| Live cards | The highlights found during the recording | `{{CARDS}}`, `{{NEW}}` |
| Live cleanup | The Apple on-device model that adds punctuation to the live draft | `{{LANGUAGE}}`, `{{TEXT}}` |

Read the default prompts in [`PromptTemplate.swift`](macos/app/Sources/RecordMeetingCore/PromptTemplate.swift).

</details>

## Privacy and data

**On your Mac only:**
- The audio, the transcripts, the notes, the highlights and the titles, in `~/Recordings`.
- The live draft (Parakeet on Core ML) and the live cleanup (the Apple on-device model).
- Your AssemblyAI API key, in the macOS Keychain.
- The log file, in `~/Library/Logs/RecordMeeting`.

**Sent out, only when you use the feature:**
- **Transcript:** the audio file goes to AssemblyAI.
- **Notes and highlights:** the transcript text goes to Anthropic, through the `claude` CLI and your own account.
- **Live draft:** the Parakeet model is downloaded one time from Hugging Face. Your audio stays on the Mac.
- **Continue in Claude or ChatGPT:** the app prepares the message. Nothing is sent until you press Send in the chat app.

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
| OpenAI Whisper API (CLI only) | ~$0.36/h |
| faster-whisper (CLI only, local) | free |
| Claude Code notes and highlights | your own Claude subscription, no extra cost |
| Live draft and live cleanup | free, on your Mac |

## Development

```bash
cd macos/app
swift build -c release          # compile
swift run RecordMeetingTests    # run the tests (not "swift test")
./build.sh                      # make and sign RecordMeeting.app in macos/app/build/
```

`build.sh` signs with your own Developer ID if you have one, else ad-hoc. Read [`CLAUDE.md`](CLAUDE.md) for the architecture and the rules of the audio pipeline. [`TESTING.md`](TESTING.md) has a manual test list.

## License

MIT. See [`LICENSE`](LICENSE).
