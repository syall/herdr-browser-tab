#!/bin/sh
# Checks the repo's prose: comments cite no requirement ids, remove.sh names nothing outside this repo, and the
# README's tests line names every step of run-all.sh, the $BROWSER and mouse-capture notes hold, and the helper
# answers the tabs ask in one place.
# Usage: sh tests/text.sh
set -u
r=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
fail=0
ids=$(cd "$r" && grep -n -E '(//|#).*(\(R[0-9]+|\bR[0-9]+ uses)' \
  helper/*.swift mod/browser-tab/*.js install.sh remove.sh tests/*.sh tests/*.mjs tests/*.swift)
if [ -n "$ids" ]; then echo "FAIL comments cite requirement ids:"; echo "$ids"; fail=1; fi
if grep -q "its package's" "$r/remove.sh"; then echo "FAIL remove.sh names a package outside this repo"; fail=1; fi
line=$(grep 'sh tests/run-all.sh' "$r/README.md")
for w in lib.js main.js link.js Core.swift browser-tab helper install remove; do
  case "$line" in *"$w"*) ;; *) echo "FAIL README tests line lacks $w"; fail=1 ;; esac
done
if grep -q 'git web--browse' "$r/README.md"; then echo "FAIL README names git web--browse, which does not read \$BROWSER"; fail=1; fi
if ! grep -q 'try the next browser' "$r/README.md"; then echo "FAIL README does not say a non-zero exit sends the address on to the next browser"; fail=1; fi
if ! grep -q 'CLAUDE_CODE_DISABLE_MOUSE=1' "$r/README.md"; then echo "FAIL README does not say how to let Herdr take a Cmd-click from Claude Code"; fail=1; fi
case "$(grep 'CLAUDE_CODE_DISABLE_MOUSE=1' "$r/README.md")" in
  *'environment variable'*restart*) ;;
  *) echo "FAIL README does not say CLAUDE_CODE_DISABLE_MOUSE=1 is an environment variable that needs a restart"; fail=1 ;;
esac
if grep -q 'that program, which opens the link' "$r/README.md"; then
  echo "FAIL README says every mouse-capturing program opens the link; only Claude Code does"; fail=1
fi
tabs=$(grep -c -E '(case|==) \(?\.tabs\b' "$r/helper/App.swift")
if [ "$tabs" != 1 ]; then echo "FAIL App.swift answers the tabs ask in $tabs places, not 1"; fail=1; fi
[ "$fail" = 0 ] && echo "text: ok"
[ "$fail" = 0 ]
