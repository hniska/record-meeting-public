#!/bin/bash
# Build RecordMeeting.app — SwiftPM build + .app bundle layout + codesign.
# Signs with a Developer ID Application identity if one is installed, else
# falls back to ad-hoc (local use only). Pass --notarize to also notarize and
# staple (needs a Developer ID identity + a stored notarytool profile).
# Idempotent: re-running rebuilds in place and updates the .app.
#
# Usage:
#   ./build.sh              # build + sign, zip to build/ (local use)
#   ./build.sh --notarize   # build + sign + notarize + staple, zip to repo root
set -e

NOTARIZE=false
for arg in "$@"; do
    case "$arg" in
        --notarize) NOTARIZE=true ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Ensure audiotee is checked out (the .audiotee path dependency must exist)
AUDIOTEE_DIR="$SCRIPT_DIR/../.audiotee"
if [ ! -d "$AUDIOTEE_DIR" ]; then
    echo "Setting up audiotee dependency first..."
    "$SCRIPT_DIR/../install.sh"
fi

echo "Building RecordMeeting (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/RecordMeeting"
if [ ! -x "$BIN_PATH" ]; then
    echo "Build completed but binary not found at $BIN_PATH" >&2
    exit 1
fi

APP_DIR="$SCRIPT_DIR/build/RecordMeeting.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/RecordMeeting"
cp "$SCRIPT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"

# The build number is the number of changes in the history, so each build of
# new code has a higher number. It is written into the bundle before the app
# is signed. With no history (no jj and no git), Info.plist keeps its value.
BUILD_NUMBER=""
if command -v jj >/dev/null 2>&1; then
    BUILD_NUMBER="$(jj log --ignore-working-copy --no-graph -r '::@ ~ root()' -T '"x\n"' 2>/dev/null | wc -l | tr -d ' ')"
fi
if [ -z "$BUILD_NUMBER" ] || [ "$BUILD_NUMBER" = "0" ]; then
    BUILD_NUMBER="$(git -C "$SCRIPT_DIR" rev-list --count HEAD 2>/dev/null || true)"
fi
if [ -n "$BUILD_NUMBER" ] && [ "$BUILD_NUMBER" != "0" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_DIR/Contents/Info.plist"
fi
echo "Build number: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_DIR/Contents/Info.plist")"

# PkgInfo marker (some macOS tools sniff this)
printf "APPL????" > "$APP_DIR/Contents/PkgInfo"

# Licence notices for the bundled dependencies. FluidAudio (on-device draft
# transcription) is Apache 2.0 and carries its own third-party notices.
FLUID_DIR="$SCRIPT_DIR/.build/checkouts/FluidAudio"
if [ -d "$FLUID_DIR" ]; then
    LIC_DIR="$APP_DIR/Contents/Resources/Licenses"
    mkdir -p "$LIC_DIR"
    [ -f "$FLUID_DIR/LICENSE" ] && cp "$FLUID_DIR/LICENSE" "$LIC_DIR/FluidAudio-LICENSE.txt"
    [ -d "$FLUID_DIR/ThirdPartyLicenses" ] && \
        cp -R "$FLUID_DIR/ThirdPartyLicenses" "$LIC_DIR/FluidAudio-ThirdParty"
else
    echo "Warning: FluidAudio checkout not found; licence notices not bundled." >&2
fi

SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Developer ID Application" | sed -E 's/.*"(.+)"$/\1/')"
if [ -n "$SIGN_ID" ]; then
    echo "Signing with Developer ID: $SIGN_ID"
    codesign --force --options runtime --timestamp \
        --entitlements "$SCRIPT_DIR/Resources/RecordMeeting.entitlements" \
        --sign "$SIGN_ID" \
        "$APP_DIR"
else
    echo "No Developer ID identity found — ad-hoc signing (local use only)."
    codesign --force --options runtime \
        --entitlements "$SCRIPT_DIR/Resources/RecordMeeting.entitlements" \
        --sign - \
        "$APP_DIR"
fi

# FluidAudio's NemoTextProcessing xcframework is a static archive linked into
# the executable, not an embedded framework, so there is nothing nested to sign
# separately. Verify that the outer signature really does cover everything.
if ! codesign --verify --deep --strict --verbose=2 "$APP_DIR" 2>&1 | tail -3; then
    echo "Code signature verification failed." >&2
    exit 1
fi

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# The repo-root zip is the download people get from GitHub, so only a notarized
# build may write it. A plain build zips into build/, which is gitignored.
LOCAL_ZIP="$SCRIPT_DIR/build/RecordMeeting.zip"

if [ "$NOTARIZE" = true ]; then
    if [ -z "$SIGN_ID" ]; then
        echo "Cannot notarize without a Developer ID identity." >&2
        exit 1
    fi
    PROFILE="${NOTARY_PROFILE:-RecordMeeting-notary}"
    echo "Notarizing (notarytool profile: $PROFILE)..."
    ditto -c -k --keepParent "$APP_DIR" "$LOCAL_ZIP"
    xcrun notarytool submit "$LOCAL_ZIP" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$APP_DIR"
    ZIP="$REPO_ROOT/RecordMeeting.zip"
else
    ZIP="$LOCAL_ZIP"
fi

echo "Creating zip..."
ditto -c -k --keepParent "$APP_DIR" "$ZIP"

if [ "$NOTARIZE" = true ]; then
    "$REPO_ROOT/scripts/check-zip.sh" "$ZIP"
fi

echo ""
echo "✅ Built: $APP_DIR"
echo "✅ Zipped: $ZIP"
if [ "$NOTARIZE" != true ]; then
    echo "   (not notarized - for local use; 'build.sh --notarize' makes a notarized zip)"
fi
echo ""
echo "Run with:"
echo "  open \"$APP_DIR\""
echo ""
echo "On first run, macOS will prompt for Microphone and Screen & System Audio Recording permissions."
