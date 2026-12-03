#!/bin/bash
# Refuse a RecordMeeting.zip whose app is not notarized with a stapled ticket.
# This is the check a downloaded copy must pass: Gatekeeper blocks anything else.
#
# Usage: scripts/check-zip.sh [path/to/RecordMeeting.zip]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZIP="${1:-$REPO_ROOT/RecordMeeting.zip}"

fail() { echo "❌ $ZIP: $1" >&2; exit 1; }

[ -f "$ZIP" ] || fail "file not found"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ditto -x -k "$ZIP" "$TMP" || fail "not a readable zip"
APP="$TMP/RecordMeeting.app"
[ -d "$APP" ] || fail "no RecordMeeting.app inside"

xcrun stapler validate -q "$APP" >/dev/null 2>&1 || fail "no notarization ticket stapled"

ASSESS="$(spctl -a -vv -t exec "$APP" 2>&1 || true)"
echo "$ASSESS" | grep -q "accepted" || fail "Gatekeeper rejects it: $ASSESS"
echo "$ASSESS" | grep -q "source=Notarized Developer ID" || fail "not notarized: $ASSESS"

echo "✅ $ZIP: notarized, stapled, accepted by Gatekeeper"
