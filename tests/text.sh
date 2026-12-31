#!/bin/sh
# Checks the repo's prose: comments cite no requirement ids, remove.sh names nothing outside this repo, and the
# README's tests line names every step of run-all.sh.
# Usage: sh tests/text.sh
set -u
r=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
fail=0
ids=$(cd "$r" && grep -n -E '(//|#).*(\(R[0-9]+|\bR[0-9]+ uses)' \
  helper/*.swift mod/browser-tab/*.js install.sh remove.sh tests/*.sh tests/*.mjs tests/*.swift)
if [ -n "$ids" ]; then echo "FAIL comments cite requirement ids:"; echo "$ids"; fail=1; fi
if grep -q "its package's" "$r/remove.sh"; then echo "FAIL remove.sh names a package outside this repo"; fail=1; fi
line=$(grep 'sh tests/run-all.sh' "$r/README.md")
for w in lib.js main.js Core.swift helper install remove; do
  case "$line" in *"$w"*) ;; *) echo "FAIL README tests line lacks $w"; fail=1 ;; esac
done
[ "$fail" = 0 ] && echo "text: ok"
[ "$fail" = 0 ]
