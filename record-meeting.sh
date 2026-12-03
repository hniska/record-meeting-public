#!/bin/bash
# Record audio from both microphone and system output (speakers/headphones)
# Automatically transcribes after recording. Default path is AssemblyAI
# (speaker-diarized); falls back to plain Whisper with --no-diarize.
#
# Usage: record-meeting.sh [options] [output_filename]
#
# Options:
#   -l, --language LANG   Language code for transcription (e.g., sv, en, de)
#                         Default: auto-detect
#   -D, --no-diarize      Use plain Whisper transcription instead of
#                         speaker-diarized AssemblyAI (default is diarized)
#   -n, --no-transcribe   Skip transcription entirely
#   -h, --help            Show this help
#
# Examples:
#   record-meeting.sh                      # Diarized, auto-detect language
#   record-meeting.sh -l sv                # Diarized, Swedish
#   record-meeting.sh -D -l en standup.mp3 # Plain Whisper (no speaker labels)
#   record-meeting.sh -n                   # Recording only, no transcription
#
# Press Ctrl+C to stop recording

set -e

# Default values
LANGUAGE=""
TRANSCRIBE=true
DIARIZE=true
OUTPUT=""

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -l|--language)
            LANGUAGE="$2"
            shift 2
            ;;
        -n|--no-transcribe)
            TRANSCRIBE=false
            shift
            ;;
        -D|--no-diarize)
            DIARIZE=false
            shift
            ;;
        -h|--help)
            head -20 "$0" | tail -n +2 | sed 's/^# //' | sed 's/^#//'
            exit 0
            ;;
        *)
            OUTPUT="$1"
            shift
            ;;
    esac
done

# Output filename (default: meeting_YYYYMMDD_HHMMSS.mp3)
OUTPUT="${OUTPUT:-meeting_$(date +%Y%m%d_%H%M%S).mp3}"
OUTPUT_DIR="$HOME/Recordings"

# Create recordings directory if it doesn't exist
mkdir -p "$OUTPUT_DIR"
OUTPUT_PATH="$OUTPUT_DIR/$OUTPUT"
if [ "$DIARIZE" = true ]; then
    TRANSCRIPT_PATH="${OUTPUT_PATH%.mp3}.diarized.txt"
else
    TRANSCRIPT_PATH="${OUTPUT_PATH%.mp3}.txt"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS=$(uname -s)

# Per-OS device detection
if [ "$OS" = "Darwin" ]; then
    AUDIOTEE="$SCRIPT_DIR/macos/.audiotee/.build/release/audiotee"
    if [ ! -x "$AUDIOTEE" ]; then
        echo "Setting up macOS audio capture helper (first run, ~30s)..."
        "$SCRIPT_DIR/macos/install.sh" || {
            echo "❌ macOS setup failed." >&2
            exit 1
        }
    fi
    MIC_DEVICE="${MACOS_MIC_DEVICE:-default}"
    SYSAUDIO_LABEL="Core Audio tap (all apps, stereo mixdown)"
    MIC_LABEL="avfoundation :$MIC_DEVICE"
else
    SINK=$(pactl get-default-sink)
    SOURCE=$(pactl get-default-source)
    SYSAUDIO_LABEL="$SINK"
    MIC_LABEL="$SOURCE"
fi

echo "🎙️  Meeting Recorder"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📢 System audio: $SYSAUDIO_LABEL"
echo "🎤 Microphone:   $MIC_LABEL"
echo "💾 Output file:  $OUTPUT_PATH"
if [ "$TRANSCRIBE" = true ]; then
    if [ -n "$LANGUAGE" ]; then
        echo "🌐 Language:     $LANGUAGE"
    else
        echo "🌐 Language:     auto-detect"
    fi
    if [ "$DIARIZE" = true ]; then
        echo "👥 Diarize:      yes (AssemblyAI)"
    else
        echo "👥 Diarize:      no (Whisper only)"
    fi
fi
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "Recording... Press Ctrl+C to stop"
echo ""

# Record both sources, merge into mono MP3
if [ "$OS" = "Darwin" ]; then
    # macOS: Core Audio tap (audiotee) for system audio + avfoundation for mic.
    # audiotee writes raw PCM to stdout; ffmpeg reads it via named pipe alongside
    # the avfoundation mic input, then amerges into a single mono MP3.
    SYSAUDIO_PIPE=$(mktemp -u "${TMPDIR:-/tmp}/systaudio_XXXXXX")
    mkfifo "$SYSAUDIO_PIPE"
    AUDIOTEE_PID=""
    cleanup_macos() {
        if [ -n "$AUDIOTEE_PID" ]; then
            kill "$AUDIOTEE_PID" 2>/dev/null || true
        fi
        rm -f "$SYSAUDIO_PIPE"
    }
    trap cleanup_macos EXIT

    # Start audiotee in background. --sample-rate 48000 triggers s16le output
    # (matching the -f s16le flags below). stderr is logged inline.
    "$AUDIOTEE" --stereo --sample-rate 48000 > "$SYSAUDIO_PIPE" 2>/dev/null &
    AUDIOTEE_PID=$!

    trap 'kill -INT $AUDIOTEE_PID 2>/dev/null || true; echo ""' INT

    ffmpeg -hide_banner -loglevel warning \
        -f avfoundation -i ":$MIC_DEVICE" \
        -f s16le -ar 48000 -ac 2 -i "$SYSAUDIO_PIPE" \
        -filter_complex "amerge=inputs=2" \
        -ac 1 \
        -codec:a libmp3lame -b:a 64k \
        "$OUTPUT_PATH" || true

    kill "$AUDIOTEE_PID" 2>/dev/null || true
    wait "$AUDIOTEE_PID" 2>/dev/null || true
    trap - INT
else
    # Linux: PulseAudio/PipeWire monitor + source.
    trap "echo ''" INT

    ffmpeg -hide_banner -loglevel warning \
        -f pulse -i "${SINK}.monitor" \
        -f pulse -i "$SOURCE" \
        -filter_complex "amerge=inputs=2" \
        -ac 1 \
        -codec:a libmp3lame -b:a 64k \
        "$OUTPUT_PATH" || true

    trap - INT
fi

echo ""
echo "✅ Recording saved to: $OUTPUT_PATH"

# Transcription
if [ "$TRANSCRIBE" = true ]; then
    echo ""

    if [ -z "$LANGUAGE" ]; then
        echo "What language was the meeting in?"
        echo "  1) Swedish (sv)"
        echo "  2) English (en)"
        read -rp "Choice [1/2, default 1]: " lang_choice
        case "$lang_choice" in
            2) LANGUAGE="en" ;;
            *) LANGUAGE="sv" ;;
        esac
        echo "Language set to: $LANGUAGE"
        echo ""
    fi
    LANG_FLAG="-l $LANGUAGE"

    if [ "$DIARIZE" = true ]; then
        if [ -z "$ASSEMBLYAI_API_KEY" ]; then
            echo "⚠️  ASSEMBLYAI_API_KEY not set - skipping diarized transcription"
            echo "   Set it with: export ASSEMBLYAI_API_KEY='your-key'"
            echo "   Or re-run with --no-diarize for plain Whisper."
            exit 0
        fi
        "$SCRIPT_DIR/diarize_remote.py" $LANG_FLAG -o "$TRANSCRIPT_PATH" "$OUTPUT_PATH"
    else
        if [ -z "$OPENAI_API_KEY" ]; then
            echo "⚠️  OPENAI_API_KEY not set - skipping transcription"
            echo "   Set it with: export OPENAI_API_KEY='your-key'"
            exit 0
        fi
        "$SCRIPT_DIR/transcribe-audio.sh" $LANG_FLAG -o "$TRANSCRIPT_PATH" "$OUTPUT_PATH"
    fi
fi
