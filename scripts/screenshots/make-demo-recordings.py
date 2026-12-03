#!/usr/bin/env python3
"""Make a Recordings folder with made-up meetings, for the README screenshots.

Every person, company and line in here is invented. The audio is spoken by the
macOS voices (`say`), so the player and the timestamps work like in a real
meeting. Needs macOS, `say`, `afinfo` and `ffmpeg`.

Usage: make-demo-recordings.py OUTPUT_DIR
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import uuid
from datetime import datetime, timedelta, timezone

GAP = 0.35  # seconds of silence between two turns

VOICES = {"Sara": "Samantha", "Tom": "Daniel", "Priya": "Karen", "Marcus": "Moira",
          "Elena": "Tessa", "You": "Samantha", "Jonas": "Daniel"}

MEETINGS = [
    {
        "stem": "meeting_20261130_100012",
        "title": "Website relaunch - weekly sync",
        "lines": [
            ("Sara", "Good morning everyone. Let's start with the launch date, because marketing needs an answer this week."),
            ("Tom", "The new checkout works in staging. The payment provider still has to approve our production keys."),
            ("Sara", "When do you expect that approval?"),
            ("Tom", "They promised Wednesday, but last time it took them almost two weeks."),
            ("Priya", "Design is done except the mobile menu. I can hand it over on Thursday."),
            ("Marcus", "For the campaign I need a fixed date at least ten days before launch."),
            ("Sara", "Then let's decide now. We launch on Tuesday the eighth of December, and we keep the old site ready as a fallback."),
            ("Tom", "That works if the keys arrive by Friday. If they don't, we have a real problem."),
            ("Sara", "Okay. Tom, can you call the payment provider today and get a firm date?"),
            ("Tom", "Yes, I'll call them after this meeting."),
            ("Priya", "One question. Do we translate the new pages into German for launch, or later?"),
            ("Marcus", "Later. German traffic is less than five percent right now."),
            ("Sara", "Agreed. German pages come in January. Priya, please send the mobile menu to Tom by Thursday."),
            ("Priya", "Will do."),
            ("Marcus", "I will book the newsletter for the eighth and prepare two social posts."),
            ("Sara", "Good. Last point: who tests the checkout with real cards before launch?"),
            ("Tom", "I can do it, but I would like a second person. Marcus, can you buy something on Monday?"),
            ("Marcus", "Sure, Monday morning works for me."),
            ("Sara", "Great. So the risk is the payment keys, and everything else is on track. Thanks everyone."),
        ],
        "notes": """# Website relaunch - weekly sync

## Summary

The team agreed to launch the new website on Tuesday 8 December, with the old site kept ready as a fallback. Checkout works in staging; the only open risk is the production keys from the payment provider, which must arrive by Friday. German pages move to January.

## Decisions

- Launch on **Tuesday 8 December**. The old site stays ready as a fallback.
- German translation comes in **January**, not at launch (under 5 % of traffic).

## Action items

| Owner | Action | Due |
|---|---|---|
| Tom | Call the payment provider and get a firm date for the production keys | Today |
| Priya | Hand over the mobile menu design to Tom | Thursday |
| Marcus | Book the newsletter for 8 December and prepare two social posts | Before launch |
| Tom, Marcus | Test the checkout with real cards | Monday |

## Risks

- The payment provider took almost two weeks last time. If the keys do not arrive by Friday, the launch date is at risk.

## Open questions

- None left open.
""",
        "cards": [
            ("blocker", "Production keys from the payment provider must arrive by Friday, or the launch slips", "Tom", "Friday",
             "That works if the keys arrive by Friday. If they don't, we have a real problem."),
            ("decision", "Launch on Tuesday 8 December, with the old site as a fallback", None, None,
             "We launch on Tuesday the eighth of December, and we keep the old site ready as a fallback."),
            ("decision", "German pages come in January, not at launch", None, "January",
             "German pages come in January."),
            ("action", "Call the payment provider and get a firm date", "Tom", "Today",
             "Tom, can you call the payment provider today and get a firm date?"),
            ("action", "Send the mobile menu design to Tom", "Priya", "Thursday",
             "Priya, please send the mobile menu to Tom by Thursday."),
            ("action", "Book the newsletter for the 8th and prepare two social posts", "Marcus", None,
             "I will book the newsletter for the eighth and prepare two social posts."),
            ("risk", "Last time the payment provider took almost two weeks", None, None,
             "last time it took them almost two weeks."),
        ],
    },
    {
        "stem": "meeting_20261127_141530",
        "title": "Customer interview - Northwind Bakery",
        "lines": [
            ("You", "Thanks for taking the time. How do you take orders from the shops today?"),
            ("Elena", "Mostly by phone, and some by email. Every morning I copy them into a spreadsheet."),
            ("You", "How long does that take?"),
            ("Elena", "About forty minutes, and on Fridays more than an hour."),
            ("You", "What goes wrong most often?"),
            ("Elena", "Changes. A shop calls at six to change an order, and the bakers already started."),
            ("You", "If the shops could change their own orders until a cut-off time, would that help?"),
            ("Elena", "Yes, a lot. A cut-off at eight the evening before would be perfect."),
        ],
        "notes": None,
        "cards": [],
    },
    {
        "stem": "meeting_20261125_090005",
        "title": "Budget check-in",
        "lines": [
            ("Jonas", "Quick check on the budget. We are at sixty percent after ten months."),
            ("Sara", "Good, then we have room for the extra test devices."),
        ],
        "notes": None,
        "cards": [],
        "audio_only": True,
    },
]


def run(*args):
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def duration(path):
    out = subprocess.run(["afinfo", path], check=True, capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "estimated duration" in line:
            return float(line.split(":")[1].split()[0])
    raise RuntimeError(f"no duration for {path}")


def hms(seconds):
    s = int(seconds)
    return f"{s // 3600:02d}:{s % 3600 // 60:02d}:{s % 60:02d}"


def iso(dt):
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def make_meeting(meeting, out_dir, work):
    stem = meeting["stem"]
    started = datetime.strptime(stem, "meeting_%Y%m%d_%H%M%S").astimezone()  # the name holds local time
    clips, utterances, t = [], [], 0.0
    for i, (speaker, text) in enumerate(meeting["lines"]):
        clip = os.path.join(work, f"{stem}_{i:02d}.aiff")
        run("say", "-v", VOICES[speaker], "-o", clip, text)
        length = duration(clip)
        utterances.append({"speaker": speaker, "start": round(t * 1000), "end": round((t + length) * 1000), "text": text})
        clips.append(clip)
        t += length + GAP

    # One file: every clip followed by a short silence, mono AAC like the app writes.
    inputs, filters = [], []
    for i, clip in enumerate(clips):
        inputs += ["-i", clip]
        filters.append(f"[{i}:a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur={GAP}[a{i}]")
    graph = ";".join(filters) + ";" + "".join(f"[a{i}]" for i in range(len(clips))) + f"concat=n={len(clips)}:v=0:a=1[out]"
    audio = os.path.join(out_dir, stem + ".m4a")
    run("ffmpeg", "-y", "-loglevel", "error", *inputs, "-filter_complex", graph, "-map", "[out]",
        "-c:a", "aac", "-b:a", "64k", audio)

    files = [audio]
    def write(suffix, text):
        path = os.path.join(out_dir, stem + suffix)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        files.append(path)

    write(".title.txt", meeting["title"] + "\n")
    if not meeting.get("audio_only"):
        write(".diarized.txt", "".join(f"[{u['speaker']}] {hms(u['start'] / 1000)}  {u['text']}\n" for u in utterances))
        write(".utterances.json", json.dumps(utterances, indent=2, ensure_ascii=False) + "\n")
    if meeting["notes"]:
        write(".notes.md", meeting["notes"])
    if meeting["cards"]:
        cards = []
        for n, (kind, text, owner, due, evidence) in enumerate(meeting["cards"]):
            start = next(u["start"] / 1000 for u in utterances if evidence in u["text"])
            seen = started + timedelta(seconds=start + 30)
            cards.append({
                "id": str(uuid.UUID(int=n + 1)), "kind": kind, "text": text, "owner": owner, "due": due,
                "evidence": [evidence], "startSeconds": round(start, 2), "status": {"state": "confirmed"},
                "firstSeenPass": 1 + n // 2, "lastSeenPass": 2 + n // 2,
                "createdAt": iso(seen), "updatedAt": iso(seen + timedelta(seconds=60)),
            })
        write(".cards.json", json.dumps({"version": 1, "pass": 6, "cards": cards}, indent=2) + "\n")

    # The list sorts by modification date: make it the end of the meeting.
    ended = (started + timedelta(seconds=t)).timestamp()
    for path in files:
        os.utime(path, (ended, ended))


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)
    work = tempfile.mkdtemp()
    try:
        for meeting in MEETINGS:
            make_meeting(meeting, out_dir, work)
            print(f"made {meeting['stem']}  {meeting['title']}")
    finally:
        shutil.rmtree(work)


if __name__ == "__main__":
    main()
