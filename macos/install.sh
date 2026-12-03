#!/bin/bash
# Clone and build audiotee (https://github.com/makeusabrew/audiotee)
# into macos/.audiotee/. Idempotent: re-running rebuilds in place.
#
# Usage:
#   ./install.sh            # build audiotee only (used by record-meeting.sh)
#   ./install.sh --with-app # also build the RecordMeeting.app GUI
set -e

WITH_APP=false
for arg in "$@"; do
    case "$arg" in
        --with-app) WITH_APP=true ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIOTEE_DIR="$SCRIPT_DIR/.audiotee"
AUDIOTEE_REPO="https://github.com/makeusabrew/audiotee.git"
AUDIOTEE_PIN="56ac9543"   # pinned commit; bump deliberately

if ! command -v swift >/dev/null 2>&1; then
    echo "Error: Swift toolchain not found." >&2
    echo "Install Xcode Command Line Tools: xcode-select --install" >&2
    exit 1
fi

if [ ! -d "$AUDIOTEE_DIR" ]; then
    echo "Cloning audiotee..."
    git clone "$AUDIOTEE_REPO" "$AUDIOTEE_DIR"
    (cd "$AUDIOTEE_DIR" && git checkout "$AUDIOTEE_PIN")
fi

cd "$AUDIOTEE_DIR"
echo "Building audiotee (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/audiotee"
if [ ! -x "$BIN_PATH" ]; then
    echo "Build completed but binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "✅ audiotee ready: $BIN_PATH"

if [ "$WITH_APP" = true ]; then
    echo ""
    echo "Building RecordMeeting.app GUI..."
    "$SCRIPT_DIR/app/build.sh"
fi
