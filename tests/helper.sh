#!/bin/sh
# The helper run headless against a 127.0.0.1 fixture server and a fixture sign-in hook (fixtures/helper_test.py),
# and the browser-tab command against it.
# It builds a test copy of the app (bundle id local.herdr-browser-tab.test) and points <state>, the hook and the
# store salt at a temp folder (HERDR_BROWSER_TAB_HOME). The panel sits far off screen. macOS only.
# Afterwards it deletes the test bundle id's own WebKit data and puts the clipboard text back (the key tests use it).
# Usage: sh tests/helper.sh     Exit 0 when every check passed, 1 otherwise.
set -u
gen=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
[ "$(uname)" = Darwin ] || { echo "skip helper.sh: needs macOS"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/helper.XXXXXX") || exit 1
T=$(cd "$T" && pwd -P) || exit 1
APP=$T/app/HerdrBrowserTab.app
FAKE=$T/app/FakeHerdr.app
id=local.herdr-browser-tab.test-$$
cleanup() {
  pkill -f "$APP/Contents/MacOS/" 2>/dev/null
  pkill -f "$FAKE/Contents/MacOS/" 2>/dev/null
  sleep 1
  rm -rf "$T" "$HOME/Library/WebKit/$id" "$HOME/Library/Caches/$id" "$HOME/Library/WebKit/$id.test-herdr"
  for d in "$HOME/Library/HTTPStorages/$id" "$HOME/Library/HTTPStorages/$id".*; do [ -e "$d" ] && rm -rf "$d"; done
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$APP/Contents/MacOS" "$FAKE/Contents/MacOS" "$T/bin"
cp "$gen/helper/Info.plist" "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$id" "$APP/Contents/Info.plist" || exit 1
echo "building the helper..."
/usr/bin/swiftc -O -parse-as-library -o "$APP/Contents/MacOS/HerdrBrowserTab" "$gen/helper/Core.swift" "$gen/helper/App.swift" > "$T/build.log" 2>&1 \
  || { echo "FAIL helper build"; tail -20 "$T/build.log"; exit 1; }
cp "$gen/helper/Info.plist" "$FAKE/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$id.test-herdr" "$FAKE/Contents/Info.plist"
plutil -replace CFBundleExecutable -string FakeHerdr "$FAKE/Contents/Info.plist"
/usr/bin/swiftc -O -o "$FAKE/Contents/MacOS/FakeHerdr" "$gen/tests/fixtures/fake-herdr.swift" > "$T/build2.log" 2>&1 || { echo "FAIL fake build"; exit 1; }
/usr/bin/swiftc -O -o "$T/bin/wins" "$gen/tests/fixtures/wins.swift" > "$T/build3.log" 2>&1 || { echo "FAIL wins build"; exit 1; }
/usr/bin/swiftc -O -parse-as-library -o "$T/bin/browser-tab" "$gen/helper/Core.swift" "$gen/helper/Cli.swift" > "$T/build4.log" 2>&1 \
  || { echo "FAIL browser-tab build"; tail -20 "$T/build4.log"; exit 1; }
FAKE_ID=$id.test-herdr /usr/bin/python3 -I "$gen/tests/fixtures/helper_test.py" "$APP" "$T/bin/wins" "$FAKE" "$T" "$T/bin/browser-tab"
