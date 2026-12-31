#!/bin/sh
# Runs mod.test.mjs: main.js, link.js and lib.js copied to a temp folder with their gpui-kit, gpui-base and herdr imports
# pointed at fixtures/fake-*.mjs, under node or the system jsc.
# Usage: sh tests/mod.sh    Exit 0 when every check passed, 1 otherwise.
set -u
t=$(cd "$(dirname "$0")" && pwd -P) || exit 1
mod="$t/../mod/browser-tab"
jsc=/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc
if command -v node > /dev/null 2>&1; then js="node"
elif [ -x "$jsc" ]; then js="$jsc -m"
else echo "skip mod.test.mjs: needs node or jsc"; exit 0; fi
T=$(mktemp -d "${TMPDIR:-/tmp}/modtest.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
cp "$mod/lib.js" "$t/mod.test.mjs" "$t"/fixtures/fake-*.mjs "$T/" || exit 1
sed -e 's#from "gpui-kit"#from "./fake-gpui-kit.mjs"#' -e 's#from "gpui-base"#from "./fake-gpui-base.mjs"#' \
  -e 's#from "herdr"#from "./fake-herdr.mjs"#' "$mod/main.js" > "$T/main.js" || exit 1
sed -e 's#from "herdr"#from "./fake-herdr.mjs"#' "$mod/link.js" > "$T/link.js" || exit 1
if grep -q 'from "\(gpui-kit\|gpui-base\|herdr\)"' "$T/main.js" "$T/link.js"; then echo "FAIL mod.sh: an import was not pointed at a fake"; exit 1; fi
out=$($js "$T/mod.test.mjs" 2>&1)
printf '%s\n' "$out"
printf '%s\n' "$out" | tail -1 | grep -q '^mod: [0-9]* passed, 0 failed$'
