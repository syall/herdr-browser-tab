#!/bin/sh
# Runs every test: lib.js (node, or the system jsc), main.js and link.js against fakes, Core.swift, the browser-tab
# command against fakes, the helper headless, install/remove on a fake HOME, and the repo's prose (text.sh).
# Usage: sh tests/run-all.sh [--affected]   (--affected runs them all)
# Exit 0 when all passed, 1 otherwise.
set -u
t=$(cd "$(dirname "$0")" && pwd -P) || exit 1
fail=0
step() { echo "== $1"; shift; if "$@"; then :; else fail=1; echo "FAILED: $*"; fi; }

mac=false; [ "$(uname)" = Darwin ] && mac=true
jsc=/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc
if command -v node > /dev/null 2>&1; then step lib.test.mjs node "$t/lib.test.mjs"
elif [ -x "$jsc" ]; then step lib.test.mjs "$jsc" -m "$t/lib.test.mjs"
elif ! $mac; then echo "skip lib.test.mjs: needs node here, or macOS (jsc)"
else echo "FAILED: lib.test.mjs needs node or jsc"; fail=1; fi
step mod.sh sh "$t/mod.sh"

if ! $mac; then echo "skip CoreTests: needs macOS (CryptoKit, /usr/bin/swiftc)"
elif [ -x /usr/bin/swiftc ]; then
  B=$(mktemp -d "${TMPDIR:-/tmp}/coretests.XXXXXX") || exit 1
  if /usr/bin/swiftc -parse-as-library -o "$B/coretests" "$t/../helper/Core.swift" "$t/CoreTests.swift" > "$B/build.log" 2>&1
  then step CoreTests "$B/coretests"
  else tail -20 "$B/build.log"; echo "FAILED: CoreTests did not build"; fail=1; fi
  rm -rf "$B"
else echo "skip CoreTests: needs /usr/bin/swiftc"; fi

step cli.sh sh "$t/cli.sh"
step helper.sh sh "$t/helper.sh"
step install-remove.sh sh "$t/install-remove.sh"
step text.sh sh "$t/text.sh"
[ "$fail" = 0 ] && echo "all passed"
[ "$fail" = 0 ]
