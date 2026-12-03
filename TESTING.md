# Testing on macOS

The macOS recording path is implemented but unverified on real hardware. If
you're testing this for the first time, please run through the steps below
and report any issues (or open a PR).

**Required:** macOS 14.2 (Sonoma) or later, Xcode Command Line Tools
(`xcode-select --install`), `ffmpeg` (`brew install ffmpeg`), and `uv`
(`brew install uv`).

---

## 1. Bootstrap audiotee

```bash
git clone https://github.com/hniska/record-meeting-public.git
cd record-meeting
./macos/install.sh
```

**Expected:** clones audiotee into `macos/.audiotee/`, runs `swift build -c
release`, prints `✅ audiotee ready: .../audiotee` after ~30 seconds.

If `swift` is missing: `xcode-select --install`, accept the license, retry.

---

## 2. Test audiotee in isolation

Play music in Safari/Spotify/anything, then in a terminal:

```bash
./macos/.audiotee/.build/release/audiotee --stereo --sample-rate 48000 > /tmp/test.pcm &
PID=$!
sleep 5
kill -INT $PID
wait $PID 2>/dev/null
```

**TCC prompt:** macOS should pop up "Terminal would like to record system
audio" (or named after your terminal app — iTerm, WezTerm, etc.). Click
**Allow**. If no prompt appears (known with iTerm), grant manually:
System Settings → Privacy & Security → **Screen & System Audio Recording**
→ enable your terminal app.

Convert and play back:

```bash
ffmpeg -y -f s16le -ar 48000 -ac 2 -i /tmp/test.pcm /tmp/test.wav
afplay /tmp/test.wav
```

**Expected:** you hear whatever was playing during the 5-second capture.

**If silent:** TCC permission was denied or not granted to the right
parent process. Check System Settings.

---

## 3. Test mic capture in isolation

```bash
ffmpeg -f avfoundation -i ":default" -t 3 /tmp/mictest.mp3
afplay /tmp/mictest.mp3
```

**TCC prompt:** macOS asks for microphone permission for your terminal.
Click **Allow**. (Or grant manually in System Settings → Privacy & Security
→ **Microphone**.)

**Expected:** 3 seconds of mic audio plays back.

If your default mic isn't the right one, list devices:

```bash
ffmpeg -f avfoundation -list_devices true -i ""
```

then test a specific index, e.g. `ffmpeg -f avfoundation -i ":1" ...`.

---

## 4. Full integration

```bash
./record-meeting.sh -n     # -n = no transcription, just record + save MP3
```

Talk for ~10 seconds while playing music. Hit **Ctrl+C**.

**Expected:**
- File saved to `~/Recordings/meeting_YYYYMMDD_HHMMSS.mp3`
- `ffprobe ~/Recordings/meeting_*.mp3` shows a valid MP3, mono, ~10s
- `afplay ~/Recordings/meeting_*.mp3` plays back a mix of your voice and
  the music

---

## 5. Transcription paths

With `OPENAI_API_KEY` set:

```bash
./record-meeting.sh -D -l en        # plain Whisper transcription
```

With `ASSEMBLYAI_API_KEY` set:

```bash
./record-meeting.sh -l en           # diarized (speaker-labeled) transcription
```

**Expected:** transcript file appears next to the MP3
(`.txt` for Whisper, `.diarized.txt` for AssemblyAI).

---

## 6. Edge cases worth checking

- **Second run:** no rebuild prompt, audiotee binary is reused.
- **Ctrl+C mid-recording:** named pipe is removed (`ls /tmp/systaudio_*`
  should be empty), audiotee process is gone (`pgrep audiotee` empty).
- **`MACOS_MIC_DEVICE=99`:** ffmpeg fails with a clear "device not found"
  error rather than hanging.
- **Permission denied:** first run with TCC denied — confirm the error
  message is comprehensible (or at least that it fails fast).

---

## What to report

If something doesn't work, please open an issue with:

1. macOS version (`sw_vers -productVersion`)
2. Terminal app (Terminal.app, iTerm2, WezTerm, Ghostty, ...)
3. Output of the failing command, including stderr
4. Whether TCC prompts appeared

Especially interested in: terminal apps where TCC prompts don't fire
automatically, and any sample-rate / format mismatches between audiotee
output and what ffmpeg expects.
