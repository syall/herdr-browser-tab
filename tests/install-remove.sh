#!/bin/sh
# install.sh and remove.sh on a fake HOME (and HERDR_APP_HOME): install puts the mod and the helper in place, remove
# takes away exactly what install made, and both run twice cleanly. macOS only (the helper is built with swiftc).
# Usage: sh tests/install-remove.sh    Exit 0 when every check passed, 1 otherwise.
set -u
gen=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
[ "$(uname)" = Darwin ] || { echo "skip install-remove.sh: needs macOS"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/install.XXXXXX") || exit 1
T=$(cd "$T" && pwd -P) || exit 1
trap 'rm -rf "$T"' EXIT
H=$T/home
mkdir -p "$H/.config/herdr-app/mods/other" "$H/.local/share/other" "$H/.local/state/other" "$H/Library/WebKit/other" "$H/.local/bin"
echo keep > "$H/.local/bin/other"
echo keep > "$H/.config/herdr-app/mods/other/main.js"
mkdir -p "$H/.config/herdr-browser-tab" && echo hook > "$H/.config/herdr-browser-tab/sign-in"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }
tree() { (cd "$H" && find . | sort); }
tree > "$T/before"
mods=$H/.config/herdr-app/mods/browser-tab
app=$H/.local/share/herdr-browser-tab/HerdrBrowserTab.app

for run in 1 2; do
  if env HOME="$H" HERDR_APP_HOME= sh "$gen/install.sh" > "$T/install$run.out" 2>&1; then ok "install run $run exits 0"
  else bad "install run $run exits 0"; sed 's/^/     | /' "$T/install$run.out" | tail -20; fi
  check "install run $run: mod files in place" \
    'for f in mod.json main.js lib.js link.js; do cmp -s "$gen/mod/browser-tab/$f" "$mods/$f" || exit 1; done'
  check "install run $run: helper binary built" '[ -x "$app/Contents/MacOS/HerdrBrowserTab" ]'
  check "install run $run: browser-tab command built" '[ -x "$H/.local/bin/browser-tab" ] && "$H/.local/bin/browser-tab" 2>&1 | grep -q "^usage: browser-tab"'
  check "install run $run: Info.plist in place" 'cmp -s "$gen/helper/Info.plist" "$app/Contents/Info.plist"'
  check "install run $run: no temp files left" '[ -z "$(find "$H" -name "*.new.*" -o -name ".build.*" -o -name "*.old")" ]'
done
tree > "$T/after"
check "install made only the mod and the helper" \
  '[ -z "$(comm -13 "$T/before" "$T/after" | grep -v -E "^\./\.config/herdr-app/mods/browser-tab|^\./\.local/share/herdr-browser-tab|^\./\.local/bin/browser-tab$")" ]'

if env HOME="$H" HERDR_APP_HOME= sh "$gen/remove.sh" > "$T/remove1.out" 2>&1; then ok "remove run 1 exits 0"; else bad "remove run 1 exits 0"; fi
if env HOME="$H" HERDR_APP_HOME= sh "$gen/remove.sh" --data > "$T/remove2.out" 2>&1; then ok "remove run 2 (--data) exits 0"; else bad "remove run 2 (--data) exits 0"; fi
check "remove leaves the home as it was before install" 'tree | cmp -s - "$T/before"'
check "remove left the other mod and the hook alone" \
  '[ "$(cat "$H/.config/herdr-app/mods/other/main.js")" = keep ] && [ "$(cat "$H/.config/herdr-browser-tab/sign-in")" = hook ] && [ "$(cat "$H/.local/bin/other")" = keep ]'
check "remove run 2 deleted nothing more" '! grep -q "^deleted" "$T/remove2.out"'

echo "install-remove: $pass passed, $fail failed"
[ "$fail" = 0 ]
