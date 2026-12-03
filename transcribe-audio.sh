#!/bin/bash
# Transcribe audio files using OpenAI Whisper API
#
# Usage: transcribe-audio.sh [options] <audio_file>
#
# Options:
#   -l, --language LANG   Language code for transcription (e.g., sv, en, de)
#                         Default: auto-detect
#   -o, --output FILE     Output transcript file (default: same name with .txt)
#   -f, --format FORMAT   Output format: text, srt, vtt, json, verbose_json
#                         Default: text
#   -h, --help            Show this help
#
# Examples:
#   transcribe-audio.sh meeting.mp3                    # Auto-detect language
#   transcribe-audio.sh -l sv meeting.mp3              # Force Swedish
#   transcribe-audio.sh -f srt -l en video.mp4         # English subtitles (SRT)
#   transcribe-audio.sh -o notes.txt recording.mp3     # Custom output file
#
# Supported formats: mp3, mp4, mpeg, mpga, m4a, wav, webm, ogg, flac

set -e

# Default values
LANGUAGE=""
OUTPUT=""
FORMAT="text"
INPUT=""

# Heuristic settings for quality fallback behavior
QUALITY_MIN_WORDS_LONG_AUDIO=40
QUALITY_MAX_TOP_WORD_RATIO=0.40
QUALITY_MIN_UNIQUE_RATIO=0.20

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -l|--language)
            LANGUAGE="$2"
            shift 2
            ;;
        -o|--output)
            OUTPUT="$2"
            shift 2
            ;;
        -f|--format)
            FORMAT="$2"
            shift 2
            ;;
        -h|--help)
            head -22 "$0" | tail -n +2 | sed 's/^# //' | sed 's/^#//'
            exit 0
            ;;
        *)
            INPUT="$1"
            shift
            ;;
    esac
done

# Validate input
if [ -z "$INPUT" ]; then
    echo "❌ Error: No input file specified"
    echo "   Usage: transcribe-audio.sh [options] <audio_file>"
    echo "   Run with -h for help"
    exit 1
fi

if [ ! -f "$INPUT" ]; then
    echo "❌ Error: File not found: $INPUT"
    exit 1
fi

# Check if OPENAI_API_KEY is set
# Determine output file extension based on format
case $FORMAT in
    text)
        EXT="txt"
        ;;
    srt)
        EXT="srt"
        ;;
    vtt)
        EXT="vtt"
        ;;
    json|verbose_json)
        EXT="json"
        ;;
    *)
        echo "❌ Error: Unknown format: $FORMAT"
        echo "   Supported: text, srt, vtt, json, verbose_json"
        exit 1
        ;;
esac

# Default output filename
if [ -z "$OUTPUT" ]; then
    # Remove extension and add new one
    OUTPUT="${INPUT%.*}.$EXT"
fi

# Check file size (Whisper API limit is 25MB)
FILE_SIZE=$(stat -c%s "$INPUT" 2>/dev/null || stat -f%z "$INPUT")
FILE_SIZE_MB=$((FILE_SIZE / 1024 / 1024))

NEEDS_SPLIT=false
if [ "$FILE_SIZE" -gt 26214400 ]; then
    NEEDS_SPLIT=true
fi

echo "📝 Transcribe Audio"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📁 Input:    $INPUT (${FILE_SIZE_MB}MB)"
echo "💾 Output:   $OUTPUT"
echo "📄 Format:   $FORMAT"
if [ -n "$LANGUAGE" ]; then
    echo "🌐 Language: $LANGUAGE"
else
    echo "🌐 Language: auto-detect"
fi
if [ "$NEEDS_SPLIT" = true ]; then
    echo "✂️  Auto-split: yes (file exceeds 25MB)"
fi
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

# Build optional parameters
LANG_PARAM=""
if [ -n "$LANGUAGE" ]; then
    LANG_PARAM="language='$LANGUAGE',"
fi

# --- Quality check for fallback decision ---
is_transcript_low_quality() {
    local transcript_file="$1"
    local audio_file="$2"
    local min_words_long="$3"
    local max_top_word_ratio="$4"
    local min_unique_ratio="$5"

    python3 - "$transcript_file" "$audio_file" "$min_words_long" "$max_top_word_ratio" "$min_unique_ratio" <<'PY'
import collections
import re
import subprocess
import sys

transcript_path = sys.argv[1]
audio_path = sys.argv[2]

try:
    text = open(transcript_path, "r", encoding="utf-8").read().strip()
except OSError:
    print("bad")
    raise SystemExit(0)

words = re.findall(r"[A-Za-z']+", text.lower())
word_count = len(words)
unique_ratio = (len(set(words)) / word_count) if word_count else 0.0
top_word_ratio = (collections.Counter(words).most_common(1)[0][1] / word_count) if word_count else 1.0

duration_s = 0.0
try:
    out = subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", audio_path],
        text=True,
    ).strip()
    duration_s = float(out or 0.0)
except Exception:
    duration_s = 0.0

is_long = duration_s >= 120
too_few_words = is_long and word_count < int(sys.argv[3]) if len(sys.argv) > 3 else is_long and word_count < 40
repetitive = word_count >= 60 and (
    top_word_ratio > float(sys.argv[4]) if len(sys.argv) > 4 else top_word_ratio > 0.40
)
low_diversity = word_count >= 60 and (
    unique_ratio < float(sys.argv[5]) if len(sys.argv) > 5 else unique_ratio < 0.20
)

if too_few_words or repetitive or low_diversity:
    print("bad")
else:
    print("ok")
PY
}

# --- Local faster-whisper transcription (text only) ---
transcribe_local_text() {
    local input_file="$1"
    local output_file="$2"
    local language="$3"

    uv run --python 3.12 --with faster-whisper --with ffmpeg-python python3 -c "
import sys
from faster_whisper import WhisperModel

inp = sys.argv[1]
outp = sys.argv[2]
lang = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else None

model = WhisperModel('small', device='cpu', compute_type='int8')
kwargs = {'beam_size': 5, 'vad_filter': True}
if lang:
    kwargs['language'] = lang

segments, info = model.transcribe(inp, **kwargs)
with open(outp, 'w', encoding='utf-8') as fh:
    for seg in segments:
        txt = (seg.text or '').strip()
        if txt:
            fh.write(txt + '\n')
" "$input_file" "$output_file" "$language"
}

# --- Transcribe a single file (used for both single-file and per-segment) ---
transcribe_single() {
    local input_file="$1"
    local output_file="$2"

    uv run --with openai python3 -c "
import sys
from openai import OpenAI

client = OpenAI()

with open('$input_file', 'rb') as audio_file:
    transcript = client.audio.transcriptions.create(
        model='whisper-1',
        file=audio_file,
        $LANG_PARAM
        response_format='$FORMAT'
    )

# Handle different response types
if '$FORMAT' in ('json', 'verbose_json'):
    import json
    output = json.dumps(transcript.model_dump(), indent=2, ensure_ascii=False)
else:
    output = transcript

with open('$output_file', 'w', encoding='utf-8') as f:
    f.write(output)
"
}

if [ "$NEEDS_SPLIT" = false ]; then
    # --- Single file, no splitting needed ---
    if [ "$FORMAT" = "text" ]; then
        echo "Transcribing locally with faster-whisper first..."
        if transcribe_local_text "$INPUT" "$OUTPUT" "$LANGUAGE"; then
            QUALITY_STATUS=$(is_transcript_low_quality "$OUTPUT" "$INPUT" "$QUALITY_MIN_WORDS_LONG_AUDIO" "$QUALITY_MAX_TOP_WORD_RATIO" "$QUALITY_MIN_UNIQUE_RATIO")
            if [ "$QUALITY_STATUS" = "ok" ]; then
                echo "Local transcript quality looks good."
            else
                echo "Local transcript quality looks poor; retrying with OpenAI Whisper API..."
                if [ -z "$OPENAI_API_KEY" ]; then
                    echo "❌ Error: OPENAI_API_KEY not set for fallback transcription"
                    echo "   Set it with: export OPENAI_API_KEY='your-key'"
                    exit 1
                fi
                transcribe_single "$INPUT" "$OUTPUT"
            fi
        else
            echo "Local faster-whisper transcription failed; falling back to OpenAI Whisper API..."
            if [ -z "$OPENAI_API_KEY" ]; then
                echo "❌ Error: OPENAI_API_KEY not set for fallback transcription"
                echo "   Set it with: export OPENAI_API_KEY='your-key'"
                exit 1
            fi
            transcribe_single "$INPUT" "$OUTPUT"
        fi
    else
        if [ -z "$OPENAI_API_KEY" ]; then
            echo "❌ Error: OPENAI_API_KEY not set"
            echo "   Set it with: export OPENAI_API_KEY='your-key'"
            exit 1
        fi
        echo "Transcribing... (this may take a minute)"
        transcribe_single "$INPUT" "$OUTPUT"
    fi

    # Preview
    PREVIEW=$(head -c 500 "$OUTPUT")
    if [ "$(wc -c < "$OUTPUT")" -gt 500 ]; then
        PREVIEW="${PREVIEW}..."
    fi
    echo "$PREVIEW"
    echo ""
    echo "✅ Transcript saved to: $OUTPUT"
else
    # --- Auto-split mode ---
    if [ -z "$OPENAI_API_KEY" ]; then
        echo "❌ Error: OPENAI_API_KEY not set"
        echo "   Set it with: export OPENAI_API_KEY='your-key'"
        exit 1
    fi

    # Calculate segment duration to keep each part under 24MB
    BITRATE=$(ffprobe -v error -show_entries format=bit_rate -of csv=p=0 "$INPUT")
    if [ -z "$BITRATE" ] || [ "$BITRATE" = "N/A" ]; then
        # Fallback: estimate from file size and duration
        DURATION=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$INPUT")
        BITRATE=$(python3 -c "print(int($FILE_SIZE * 8 / $DURATION))")
    fi
    # 24MB in bits / bitrate = seconds per segment
    SEGMENT_SECS=$(python3 -c "print(int(24 * 1024 * 1024 * 8 / $BITRATE))")

    SPLIT_DIR=$(mktemp -d)
    trap "rm -rf '$SPLIT_DIR'" EXIT

    echo "Splitting into ~${SEGMENT_SECS}s segments..."
    INPUT_EXT="${INPUT##*.}"
    ffmpeg -hide_banner -loglevel warning \
        -i "$INPUT" \
        -f segment -segment_time "$SEGMENT_SECS" \
        -c copy \
        "$SPLIT_DIR/seg%03d.$INPUT_EXT"

    SEGMENTS=("$SPLIT_DIR"/seg*."$INPUT_EXT")
    NUM_SEGMENTS=${#SEGMENTS[@]}
    echo "Split into $NUM_SEGMENTS segments"
    echo ""

    # Transcribe each segment
    for i in "${!SEGMENTS[@]}"; do
        SEG="${SEGMENTS[$i]}"
        SEG_OUT="$SPLIT_DIR/out_$(printf '%03d' "$i").$EXT"
        echo "Transcribing segment $((i+1))/$NUM_SEGMENTS..."
        transcribe_single "$SEG" "$SEG_OUT"
    done

    echo ""
    echo "Merging transcripts..."

    # Merge results based on format
    uv run --with openai python3 -c "
import glob, json, re, os, sys

split_dir = '$SPLIT_DIR'
fmt = '$FORMAT'
output_path = '$OUTPUT'
input_file = '$INPUT'
input_ext = '$INPUT_EXT'
num_segments = $NUM_SEGMENTS
ext = '$EXT'

# Get duration of each segment (needed for timestamp offsetting)
import subprocess
def get_duration(path):
    result = subprocess.run(
        ['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', path],
        capture_output=True, text=True
    )
    return float(result.stdout.strip())

seg_files = sorted(glob.glob(os.path.join(split_dir, 'seg*.' + input_ext)))
out_files = sorted(glob.glob(os.path.join(split_dir, 'out_*.' + ext)))

if fmt == 'text':
    # Simple concatenation
    parts = []
    for f in out_files:
        with open(f, 'r', encoding='utf-8') as fh:
            parts.append(fh.read().strip())
    merged = '\n'.join(parts)
    with open(output_path, 'w', encoding='utf-8') as fh:
        fh.write(merged)

elif fmt in ('srt', 'vtt'):
    # Offset subtitle indices and timestamps
    def parse_ts_srt(ts):
        \"\"\"Parse SRT timestamp HH:MM:SS,mmm to seconds.\"\"\"
        h, m, rest = ts.split(':')
        s, ms = rest.split(',')
        return int(h)*3600 + int(m)*60 + int(s) + int(ms)/1000

    def format_ts_srt(seconds):
        \"\"\"Format seconds to SRT timestamp HH:MM:SS,mmm.\"\"\"
        h = int(seconds // 3600)
        m = int((seconds % 3600) // 60)
        s = int(seconds % 60)
        ms = int(round((seconds - int(seconds)) * 1000))
        return f'{h:02d}:{m:02d}:{s:02d},{ms:03d}'

    def parse_ts_vtt(ts):
        \"\"\"Parse VTT timestamp HH:MM:SS.mmm to seconds.\"\"\"
        parts = ts.split(':')
        if len(parts) == 3:
            h, m, rest = parts
        else:
            h = 0
            m, rest = parts
        s, ms = rest.split('.')
        return int(h)*3600 + int(m)*60 + int(s) + int(ms)/1000

    def format_ts_vtt(seconds):
        \"\"\"Format seconds to VTT timestamp HH:MM:SS.mmm.\"\"\"
        h = int(seconds // 3600)
        m = int((seconds % 3600) // 60)
        s = int(seconds % 60)
        ms = int(round((seconds - int(seconds)) * 1000))
        return f'{h:02d}:{m:02d}:{s:02d}.{ms:03d}'

    if fmt == 'srt':
        parse_ts = parse_ts_srt
        format_ts = format_ts_srt
        ts_pattern = re.compile(r'(\d{2}:\d{2}:\d{2},\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2},\d{3})')
    else:
        parse_ts = parse_ts_vtt
        format_ts = format_ts_vtt
        ts_pattern = re.compile(r'(\d{2}:\d{2}:\d{2}\.\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2}\.\d{3})')

    all_blocks = []
    time_offset = 0.0
    subtitle_index = 1

    for seg_idx in range(num_segments):
        with open(out_files[seg_idx], 'r', encoding='utf-8') as fh:
            content = fh.read()

        # Skip VTT header
        if fmt == 'vtt':
            lines = content.split('\n')
            start = 0
            for li, line in enumerate(lines):
                if ts_pattern.search(line):
                    start = li
                    break
            content = '\n'.join(lines[start:])

        # Process each subtitle block
        blocks = re.split(r'\n\s*\n', content.strip())
        for block in blocks:
            if not block.strip():
                continue
            lines = block.strip().split('\n')
            new_lines = []
            for line in lines:
                m = ts_pattern.search(line)
                if m:
                    start = parse_ts(m.group(1)) + time_offset
                    end = parse_ts(m.group(2)) + time_offset
                    new_lines.append(f'{format_ts(start)} --> {format_ts(end)}')
                elif re.match(r'^\d+$', line.strip()):
                    # Replace subtitle index (SRT)
                    new_lines.append(str(subtitle_index))
                    subtitle_index += 1
                else:
                    new_lines.append(line)
            all_blocks.append('\n'.join(new_lines))

        # Add this segment's duration to offset
        time_offset += get_duration(seg_files[seg_idx])

    if fmt == 'vtt':
        merged = 'WEBVTT\n\n' + '\n\n'.join(all_blocks) + '\n'
    else:
        merged = '\n\n'.join(all_blocks) + '\n'

    with open(output_path, 'w', encoding='utf-8') as fh:
        fh.write(merged)

elif fmt == 'json':
    # Merge text fields
    texts = []
    for f in out_files:
        with open(f, 'r', encoding='utf-8') as fh:
            data = json.load(fh)
            texts.append(data.get('text', ''))
    merged = {'text': ' '.join(texts)}
    with open(output_path, 'w', encoding='utf-8') as fh:
        json.dump(merged, fh, indent=2, ensure_ascii=False)

elif fmt == 'verbose_json':
    # Merge text and offset segment timestamps
    all_text = []
    all_segments = []
    time_offset = 0.0

    for seg_idx in range(num_segments):
        with open(out_files[seg_idx], 'r', encoding='utf-8') as fh:
            data = json.load(fh)
        all_text.append(data.get('text', ''))
        for seg in data.get('segments', []):
            seg['start'] = seg.get('start', 0) + time_offset
            seg['end'] = seg.get('end', 0) + time_offset
            seg['id'] = len(all_segments)
            all_segments.append(seg)
        time_offset += get_duration(seg_files[seg_idx])

    merged = {
        'text': ' '.join(all_text),
        'segments': all_segments,
        'language': data.get('language', ''),
    }
    with open(output_path, 'w', encoding='utf-8') as fh:
        json.dump(merged, fh, indent=2, ensure_ascii=False)

print('Merge complete.')
"

    # Preview
    PREVIEW=$(head -c 500 "$OUTPUT")
    if [ "$(wc -c < "$OUTPUT")" -gt 500 ]; then
        PREVIEW="${PREVIEW}..."
    fi
    echo "$PREVIEW"
    echo ""
    echo "✅ Transcript saved to: $OUTPUT ($NUM_SEGMENTS segments merged)"
fi
