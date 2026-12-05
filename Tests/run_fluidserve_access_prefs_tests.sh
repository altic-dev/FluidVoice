#!/bin/bash
# Regression for the fluidvoice meeting-access preference bypass:
# CFPreferencesCopyAppValue also searches the process argument domain, so
# `-FluidServeMeetingAccessEnabled '<true/>'` used to switch sharing on.
# Requires macOS with swiftc (Full Xcode or Command Line Tools).
set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
    echo "This regression needs macOS (CFPreferences / fluidvoice)." >&2
    exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/fluidserve-access-prefs.XXXXXX")"
BUNDLE_ID="com.FluidVoice.access-prefs-regress.$$"
MEETING_DIR=""
cleanup() {
    if [ -n "$MEETING_DIR" ]; then rm -rf "$MEETING_DIR"; fi
    defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

APP="$WORK/FakeFluid.app"
HELPERS="$APP/Contents/Helpers"
mkdir -p "$HELPERS"
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>FakeFluid</string>
</dict></plist>
PLIST

echo "Building fluidvoice with swiftc..."
swiftc -O \
    -module-name FluidVoiceCLI \
    -o "$HELPERS/fluidvoice" \
    "$ROOT/Sources/FluidVoiceCLI/main.swift" \
    "$ROOT/Sources/Fluid/Services/FluidServe/FluidServeCommand.swift" \
    "$ROOT/Sources/Fluid/Services/FluidServe/FluidServeMeetings.swift" \
    "$ROOT/Sources/Fluid/Services/FluidServe/FluidServeSkill.swift"

TOOL="$HELPERS/fluidvoice"
KEY="FluidServeMeetingAccessEnabled"
MEETINGS="$HOME/Library/Application Support/FluidVoice/Meetings"
MEETING_ID="$(uuidgen)"
MEETING_DIR="$MEETINGS/$MEETING_ID"
mkdir -p "$MEETING_DIR"

# Synthetic finished meeting so a successful bypass would print transcript text.
python3 - "$MEETING_DIR/session.json" "$MEETING_ID" <<'PY'
import json, sys, uuid
path, meeting_id = sys.argv[1], sys.argv[2]
speaker = str(uuid.uuid4())
doc = {
    "id": meeting_id,
    "title": "Access prefs regression",
    "languageCode": "en-US",
    "startedAt": "2026-01-01T12:00:00Z",
    "endedAt": "2026-01-01T12:05:00Z",
    "state": "completed",
    "speakers": [{"id": speaker, "displayName": "Alex", "isLocalUser": True}],
    "transcriptSegments": [{
        "start": {"value": 0, "timescale": 1000},
        "end": {"value": 1000, "timescale": 1000},
        "speakerID": speaker,
        "text": "secret transcript line",
    }],
}
open(path, "w", encoding="utf-8").write(json.dumps(doc))
PY

defaults write "$BUNDLE_ID" "$KEY" -bool false

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

status_out="$("$TOOL" status 2>&1 || true)"
echo "$status_out" | grep -q "Meeting access: off" || fail "stored false should report access off; got: $status_out"
pass "stored false -> access off"

for value in "YES" "<true/>" "1"; do
    out="$("$TOOL" status -"$KEY" "$value" 2>&1 || true)"
    echo "$out" | grep -q "Meeting access: on" && fail "status -$KEY $value switched access on: $out"
    echo "$out" | grep -q "Meeting access: off" || fail "status -$KEY $value should stay off: $out"

    set +e
    list_out="$("$TOOL" meet list -- -"$KEY" "$value" 2>&1)"
    list_code=$?
    show_out="$("$TOOL" meet show latest -- -"$KEY" "$value" 2>&1)"
    show_code=$?
    set -e
    [ "$list_code" = "2" ] || fail "meet list -- -$KEY $value exit $list_code: $list_out"
    echo "$list_out" | grep -qi "secret transcript" && fail "meet list leaked transcript for $value"
    [ "$show_code" = "2" ] || fail "meet show latest -- -$KEY $value exit $show_code: $show_out"
    echo "$show_out" | grep -qi "secret transcript" && fail "meet show leaked transcript for $value"
    pass "argument $value cannot enable sharing"
done

defaults write "$BUNDLE_ID" "$KEY" -bool true
status_on="$("$TOOL" status 2>&1 || true)"
echo "$status_on" | grep -q "Meeting access: on" || fail "stored true should report access on; got: $status_on"
pass "stored true -> access on"

echo "All fluidserve access-prefs regressions passed."
