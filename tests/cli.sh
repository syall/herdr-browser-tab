#!/bin/sh
# The browser-tab command, built here, against a fake herdr-app, hc and system opener first on PATH and a temp
# HERDR_BROWSER_TAB_HOME: argv, HC_TERMINAL_ID and address refusals with their exit codes and texts, the $BROWSER
# fallback, and shot refusing an existing path. No Browser tab runs here, so nothing may ever be written to the
# state folder. A running helper is covered by helper.sh. macOS only.
# Usage: sh tests/cli.sh    Exit 0 when every check passed, 1 otherwise.
set -u
gen=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
[ "$(uname)" = Darwin ] || { echo "skip cli.sh: needs macOS"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/cli.XXXXXX") || exit 1
T=$(cd "$T" && pwd -P) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/hc" "$T/h" "$T/files"
CLI=$T/bin/browser-tab
/usr/bin/swiftc -O -parse-as-library -o "$CLI" "$gen/helper/Core.swift" "$gen/helper/Cli.swift" > "$T/build.log" 2>&1 \
  || { echo "FAIL cli build"; tail -20 "$T/build.log"; exit 1; }

cat > "$T/bin/herdr-app" <<EOF
#!/bin/sh
[ "\$1" = ls ] || exit 2
cat "$T/ls.json"
EOF
cat > "$T/bin/hc" <<EOF
#!/bin/sh
[ "\$1" = get ] && [ "\$3" = --json ] && [ -f "$T/hc/\$2" ] && cat "$T/hc/\$2"
EOF
cat > "$T/opener" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T/opened"
EOF
chmod +x "$T/bin/herdr-app" "$T/bin/hc" "$T/opener"
long=$(printf 'x%.0s' $(seq 65))
cat > "$T/ls.json" <<EOF
{"spaces": [
  {"id": "spA", "machine": null, "tabs": [{"id": "tbA", "terminals": [{"terminal": "tA", "sub_agents": ["tSub"]}, {"terminal": "k9"}]}]},
  {"id": "spC", "machine": null, "tabs": [{"id": "tbC", "terminals": [{"terminal": "tTwo", "sub_agents": []}]}]},
  {"id": "spD", "machine": null, "tabs": [{"id": "tbD", "terminals": [{"terminal": "tTwo", "sub_agents": []}]}]},
  {"id": "m/spR", "machine": "m", "tabs": [{"id": "m/tbR", "terminals": [{"terminal": "tRemote", "sub_agents": []}]}]},
  {"id": "a@b", "machine": null, "tabs": [{"id": "tb1", "terminals": [{"terminal": "tAt"}]}]},
  {"id": "..", "machine": null, "tabs": [{"id": "tb2", "terminals": [{"terminal": "tDots"}]}]},
  {"id": "$long", "machine": null, "tabs": [{"id": "tb3", "terminals": [{"terminal": "tLong"}]}]}
]}
EOF
for i in 0 1 2 3 4 5 6 7 8; do echo "{\"parent\": \"k$((i + 1))\"}" > "$T/hc/k$i"; done
echo '{"parent": "lb"}' > "$T/hc/la"
echo '{"parent": "la"}' > "$T/hc/lb"
echo '{"parent": "tA"}' > "$T/hc/tChild"

pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; sed 's/^/     | /' "$T/out" "$T/err" | tail -6; }
P="$T/bin:/usr/bin:/bin"
# bt <terminal id, or - for none> <args...>: runs the command; $code is its exit code.
bt() {
  id=$1; shift
  rm -f "$T/opened"
  if [ "$id" = - ]; then
    (cd "$T/files" && env -i HOME="$T/h" PATH="$P" HERDR_BROWSER_TAB_HOME="$T/h" HERDR_BROWSER_TAB_TEST=1 HERDR_BROWSER_TAB_OPENER="$T/opener" \
      "$CLI" "$@") > "$T/out" 2> "$T/err"
  else
    (cd "$T/files" && env -i HC_TERMINAL_ID="$id" HOME="$T/h" PATH="$P" HERDR_BROWSER_TAB_HOME="$T/h" HERDR_BROWSER_TAB_TEST=1 \
      HERDR_BROWSER_TAB_OPENER="$T/opener" "$CLI" "$@") > "$T/out" 2> "$T/err"
  fi
  code=$?
}
said() { /usr/bin/python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["error"])' "$T/out" 2> /dev/null; }
nothing() { [ ! -e "$T/h/state" ] && [ ! -e "$T/opened" ]; }
# expect <name> <code> [error text]: the exit code, the answer's error text, and nothing written or opened.
expect() {
  if [ "$code" = "$2" ] && { [ $# -lt 3 ] || [ "$(said)" = "$3" ]; } && nothing; then ok "$1"; else bad "$1 (exit $code, want $2${3:+: $3})"; fi
}

# argv: usage on stderr, exit 2
for args in "" "opne" "OPEN" "-h" "--help" "open -x https://a.test" "click --x" "open --tab" "read --tab t1 --tab t1" \
  "read --tab --tab t1" "read --tab t0x" "read --tab T1" "read --tab t1234567" "read --tab ../t1" "read --tab t1/.." \
  "read extra" "open" "open a b" "type @1" "click @0" "click @-1" "click @1x" "click @" "key Enter" "key f1" "show T1" \
  "close" "tabs --tab t1" "show t1 t2" "-a" "--args" "shot"; do
  # shellcheck disable=SC2086
  bt tA $args
  if [ "$code" = 2 ] && grep -q "^usage: browser-tab" "$T/err" && [ ! -s "$T/out" ] && nothing; then ok "argv '$args': usage, exit 2"
  else bad "argv '$args': usage, exit 2 (exit $code)"; fi
done
bt tA read --tab ""; [ "$code" = 2 ] && nothing && ok "argv --tab '': exit 2" || bad "argv --tab '': exit 2"
bt tA type "@1" "$(head -c 32769 /dev/zero | tr '\0' x)"; [ "$code" = 2 ] && nothing && ok "text of 32 KiB + 1: exit 2" || bad "text of 32 KiB + 1: exit 2"
bt tA click "$(head -c 1025 /dev/zero | tr '\0' a)"; [ "$code" = 2 ] && nothing && ok "selector of 1025 characters: exit 2" || bad "selector of 1025 characters: exit 2"
bt tA type @3 -- -5; expect "type @3 -- -5 gets past argv (no tab here: exit 3)" 3 "No Browser tab is running in this space: open one (palette: Browser) or show it once"

# addresses: the address field's refusal, from open and from the $BROWSER form; never the opener
noaddr="addresses are not opened here"
while IFS='|' read -r addr why; do
  bt tA open "$addr"; expect "open '$addr' refused" 1 "$why"
  bt tA "$addr"; expect "\$BROWSER '$addr' refused" 1 "$why"
done <<EOF
javascript:alert(1)|javascript: $noaddr
JAVASCRIPT:x|JAVASCRIPT: $noaddr
file:///etc/passwd|file: $noaddr
data:text/html,x|data: $noaddr
about:config|about: $noaddr
about:blank#x|about: $noaddr
https://|That address has no host
https://%|That address has no host
http://a b|A web address has no spaces or control characters
EOF
bt tA open ""; expect "open '' refused" 1 "Type a web address"
nl=$(printf 'https://a.test\n-x')
bt tA open "$nl"; expect "open with a newline refused" 1 "A web address has no spaces or control characters"
bt tA "$nl"; expect "\$BROWSER with a newline refused" 1 "A web address has no spaces or control characters"

# HC_TERMINAL_ID and the space
notin="This terminal is not in a Herdr space"
notid="HC_TERMINAL_ID is not a Herdr terminal id"
for id in "--help" "../t1" "t1 t2" "$long"; do
  bt "$id" read; expect "HC_TERMINAL_ID '$id' refused" 1 "$notid"
  bt "$id" https://a.test; expect "HC_TERMINAL_ID '$id' refused for the \$BROWSER form too" 1 "$notid"
done
bt - read; expect "no HC_TERMINAL_ID: refused" 1 "$notin"
bt "" read; expect "an empty HC_TERMINAL_ID: refused" 1 "$notin"
bt tRemote read; expect "an id in a remote space only: not in a space" 1 "$notin"
bt tNobody read; expect "an id in no space: not in a space" 1 "$notin"
bt tTwo read; expect "an id in two spaces: refused" 1 "This terminal is listed in more than one space"
bt la read; expect "a parent loop: not in a space" 1 "$notin"
bt k0 read; expect "a chain of 9 parents: not in a space" 1 "$notin"
bt k1 read; expect "a chain of 8 parents reaches space A (no tab: exit 3)" 3
bt tSub read; expect "a sub-agent's space (no tab: exit 3)" 3
bt tChild read; expect "a terminal whose parent is in space A (no tab: exit 3)" 3
for id in tAt tDots tLong; do bt "$id" read; expect "a space id that has no key ($id): refused" 1 "This space can't have a browser"; done
P="/usr/bin:/bin"
bt tA read; expect "herdr-app not on PATH: not in a space" 1 "$notin"
P="$T/bin:/usr/bin:/bin"
cp "$T/ls.json" "$T/ls.good"
echo '{not json' > "$T/ls.json"
bt tA read; expect "herdr-app printing bad JSON: refused" 1 "herdr-app ls did not list the spaces"
cp "$T/ls.good" "$T/ls.json"

# no Browser tab: exit 3; the $BROWSER form hands http(s) to the opener instead
bt tA read; expect "no tab in the space: exit 3" 3 "No Browser tab is running in this space: open one (palette: Browser) or show it once"
for id in tA -; do
  bt "$id" HTTPS://A.test/x?q=1
  if [ "$code" = 0 ] && [ "$(cat "$T/opened" 2> /dev/null)" = "https://A.test/x?q=1" ] && [ ! -e "$T/h/state" ]; then ok "\$BROWSER with no tab ($id): the opener gets the normalised address"
  else bad "\$BROWSER with no tab ($id): the opener gets the normalised address"; fi
done
bt tA localhost:8080
if [ "$code" = 0 ] && [ "$(cat "$T/opened" 2> /dev/null)" = "http://localhost:8080" ]; then ok "\$BROWSER localhost:8080 opens http://localhost:8080"; else bad "\$BROWSER localhost:8080"; fi
bt tA about:blank; expect "\$BROWSER about:blank with no tab: not handed to the opener" 3
rm -f "$T/opened"
(cd "$T/files" && env -i HOME="$T/h" PATH="$P" BROWSER=browser-tab HERDR_BROWSER_TAB_HOME="$T/h" HERDR_BROWSER_TAB_TEST=1 \
  HERDR_BROWSER_TAB_OPENER="$T/opener" /usr/bin/python3 -I -m webbrowser https://example.test/w) > "$T/out" 2> "$T/err"
if [ "$(cat "$T/opened" 2> /dev/null)" = "https://example.test/w" ]; then ok "BROWSER=browser-tab python3 -m webbrowser: the opener gets it when no tab runs"
else bad "BROWSER=browser-tab python3 -m webbrowser"; fi

# shot never writes over a path or through a symlink
echo keep > "$T/files/old.png"
ln -s "$T/files/target.png" "$T/files/link.png"
bt tA shot old.png; expect "shot to an existing file: refused" 1 "old.png exists: name a new file"
bt tA shot link.png; expect "shot to a symlink: refused" 1 "link.png exists: name a new file"
if [ "$(cat "$T/files/old.png")" = keep ] && [ ! -e "$T/files/target.png" ]; then ok "shot left both paths alone"; else bad "shot left both paths alone"; fi

echo "cli: $pass passed, $fail failed"
[ "$fail" = 0 ]
