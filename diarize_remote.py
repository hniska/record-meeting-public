#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = [
#   "assemblyai>=0.35",
# ]
# ///
"""
Remote speaker-diarized transcription via AssemblyAI.

Uploads the audio file, requests transcription with speaker labels, and writes
a [SPEAKER] labeled transcript. A 45-min meeting processes in ~30-60 seconds.

Usage:
  ./diarize_remote.py recording.mp3
  ./diarize_remote.py -l sv recording.mp3
  ./diarize_remote.py -o out.txt recording.mp3

Environment:
  ASSEMBLYAI_API_KEY  AssemblyAI API key.

Pricing: ~$0.23/hour of audio (Universal-3.5 Pro + speaker_labels, Sep 2026).
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path


def format_timestamp(ms: int) -> str:
    seconds = ms // 1000
    h = seconds // 3600
    m = (seconds % 3600) // 60
    s = seconds % 60
    return f"{h:02d}:{m:02d}:{s:02d}"


def utterances_path(transcript_path: Path) -> Path:
    """meeting_x.diarized.txt -> meeting_x.utterances.json"""
    name = transcript_path.name
    base = name[:-len(".diarized.txt")] if name.endswith(".diarized.txt") \
        else transcript_path.stem
    return transcript_path.with_name(base + ".utterances.json")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Transcribe audio with speaker diarization via AssemblyAI.",
    )
    parser.add_argument("audio", type=Path, help="Input audio file.")
    parser.add_argument("-o", "--output", type=Path,
                        help="Output transcript path (default: <input>.diarized.txt).")
    parser.add_argument("-l", "--language",
                        help="Language code (e.g. sv, en). Default: auto-detect.")
    parser.add_argument("--speakers-expected", type=int,
                        help="Hint the expected number of speakers.")
    args = parser.parse_args()

    if not args.audio.is_file():
        print(f"Error: file not found: {args.audio}", file=sys.stderr)
        return 1

    api_key = os.environ.get("ASSEMBLYAI_API_KEY")
    if not api_key:
        print("Error: ASSEMBLYAI_API_KEY not set.", file=sys.stderr)
        return 1

    output_path = args.output or args.audio.with_suffix(".diarized.txt")

    import assemblyai as aai

    aai.settings.api_key = api_key

    # Universal-3.5 Pro covers 18 languages, Swedish among them, and diarizes
    # in the same pass. The API falls back to Universal-2 for any other one.
    config_kwargs = {"speaker_labels": True,
                     "speech_models": ["universal-3-5-pro", "universal-2"]}
    if args.language:
        config_kwargs["language_code"] = args.language
    else:
        # No -l given → enable detection. Without this an absent language_code
        # silently defaults to English (en_us) rather than auto-detecting.
        config_kwargs["language_detection"] = True
    if args.speakers_expected is not None:
        config_kwargs["speakers_expected"] = args.speakers_expected

    config = aai.TranscriptionConfig(**config_kwargs)
    transcriber = aai.Transcriber(config=config)

    print(f"Uploading and transcribing {args.audio.name} ...", file=sys.stderr)
    transcript = transcriber.transcribe(str(args.audio))

    if transcript.status == aai.TranscriptStatus.error:
        print(f"Transcription failed: {transcript.error}", file=sys.stderr)
        return 1

    utterances = transcript.utterances or []
    if not utterances:
        print("Warning: no utterances returned. Writing plain transcript.",
              file=sys.stderr)
        output_path.write_text((transcript.text or "") + "\n", encoding="utf-8")
        return 0

    lines = []
    for u in utterances:
        lines.append(
            f"[SPEAKER_{u.speaker}] {format_timestamp(u.start)}  {u.text}"
        )
    output_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    # The transcript keeps only start times. The macOS app reads this file
    # for exact talk time per speaker (same format as AssemblyAIClient).
    timing_path = utterances_path(output_path)
    timing = [{"speaker": u.speaker, "start": u.start, "end": u.end,
               "text": u.text} for u in utterances]
    timing_path.write_text(json.dumps(timing, ensure_ascii=False, indent=2),
                           encoding="utf-8")

    speakers = sorted({u.speaker for u in utterances})
    print(f"\nWrote {output_path} and {timing_path.name}", file=sys.stderr)
    print(f"{len(utterances)} utterances across {len(speakers)} speakers: "
          f"{', '.join(speakers)}", file=sys.stderr)
    print("\n--- preview ---", file=sys.stderr)
    for line in lines[:5]:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
