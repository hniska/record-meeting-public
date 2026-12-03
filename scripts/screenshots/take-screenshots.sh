#!/bin/bash
# Take the README screenshots from made-up meetings. No real recording is used.
#
# Runs a copy of the built app with its own bundle ID and process name
# (RecordMeetingDemo) against a temporary home folder, so the real app, its
# preferences, its saved window frames and ~/Recordings are not touched. Only
# the windows of the copy are captured (by window ID), never the screen.
#
# Needs: a built app (./macos/app/build.sh), ffmpeg, and for the terminal that
# runs this script: Accessibility and Screen & System Audio Recording in
# System Settings > Privacy & Security.
#
# The Settings window is not captured: it reads the AssemblyAI key from the
# Keychain, and a copy with another signature makes macOS ask for a password.
#
# Usage: scripts/screenshots/take-screenshots.sh [OUTPUT_DIR]   (default docs/screenshots)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HERE="$REPO_ROOT/scripts/screenshots"
OUT="${1:-$REPO_ROOT/docs/screenshots}"
SOURCE_APP="$REPO_ROOT/macos/app/build/RecordMeeting.app"
NAME=RecordMeetingDemo
BUNDLE_ID=se.niska.RecordMeeting.demo

[ -d "$SOURCE_APP" ] || { echo "❌ build the app first: ./macos/app/build.sh" >&2; exit 1; }
! pgrep -x "$NAME" >/dev/null || { echo "❌ $NAME already runs; quit it first" >&2; exit 1; }

TMP="$(mktemp -d)"
APP_PID=""
cleanup() {
    [ -z "$APP_PID" ] || kill "$APP_PID" 2>/dev/null || true
    defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT

echo "Making the demo meetings..."
uv run --no-project python "$HERE/make-demo-recordings.py" "$TMP/home/Recordings"

echo "Preparing the demo copy of the app..."
APP="$TMP/$NAME.app"
ditto "$SOURCE_APP" "$APP"
mv "$APP/Contents/MacOS/RecordMeeting" "$APP/Contents/MacOS/$NAME"
/usr/libexec/PlistBuddy \
    -c "Set :CFBundleIdentifier $BUNDLE_ID" \
    -c "Set :CFBundleExecutable $NAME" \
    -c "Set :CFBundleName $NAME" "$APP/Contents/Info.plist"
codesign --force --deep -s - "$APP" 2>/dev/null

# Prints "id layer x,y wxh name" for each on-screen window of a process.
cat > "$TMP/winlist.swift" <<'EOF'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
  print(w[kCGWindowNumber as String]!, w[kCGWindowLayer as String]!, w[kCGWindowName as String] ?? "-")
}
EOF
swiftc -O -o "$TMP/winlist" "$TMP/winlist.swift"

HOME="$TMP/home" CFFIXED_USER_HOME="$TMP/home" "$APP/Contents/MacOS/$NAME" >"$TMP/app.log" 2>&1 &
APP_PID=$!

ui() { osascript -e "tell application \"System Events\" to tell process \"$NAME\"
$1
end tell" >/dev/null; }
window_id() { # window title
    local id i
    for i in $(seq 1 30); do
        id="$("$TMP/winlist" "$APP_PID" | awk -v t="$1" '$2 == 0 { n = $1; $1 = $2 = ""; sub(/^ +/, ""); if ($0 == t) { print n; exit } }')"
        [ -n "$id" ] && { echo "$id"; return; }
        sleep 0.3
    done
    echo "❌ no window '$1'" >&2; return 1
}
shot() { # window id, file name
    sleep 1.2
    screencapture -x -o -l "$1" "$OUT/$2"
    echo "  $OUT/$2"
}

for i in $(seq 1 30); do ui "get menu bar item 1 of menu bar 2" 2>/dev/null && break; sleep 0.5; done
mkdir -p "$OUT"
echo "Capturing..."

ui 'click menu bar item 1 of menu bar 2
delay 0.5
click menu item "Open Recordings…" of menu 1 of menu bar item 1 of menu bar 2'
REC="$(window_id Recordings)"
# Row 1 is the "This Week" heading; row 2 is the newest meeting.
ui 'set selected of row 2 of outline 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1 to true'
shot "$REC" transcript.png
for tab in Notes Highlights Speakers; do
    osascript "$HERE/press.applescript" "$NAME" AXRadioButton "$tab" >/dev/null
    shot "$REC" "$(echo "$tab" | tr '[:upper:]' '[:lower:]').png"
done

ui 'click menu bar item 1 of menu bar 2
delay 0.5
click menu item "Help" of menu 1 of menu bar item 1 of menu bar 2
delay 0.4
click menu item "Where Is RecordMeeting?" of menu 1 of menu item "Help" of menu 1 of menu bar item 1 of menu bar 2'
shot "$(window_id 'Welcome to RecordMeeting')" welcome.png

echo "✅ screenshots written to $OUT. Look at each one before you commit them."
