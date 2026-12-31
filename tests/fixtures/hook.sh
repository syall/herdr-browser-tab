#!/bin/sh
# Fixture sign-in hook for helper.sh. Its folder holds what it does: hookout (stdout), hookcode (exit code),
# hookhang (hang 20 s with a child), hookslow (take 3 s), hookbig (2 MB of output). It records each argument in hookargs.
h=$(dirname "$0")
printf '%s\n' "$1" >> "$h/hookargs"
if [ -f "$h/hookhang" ]; then sleep 20.0271 & sleep 20.0271; fi
if [ -f "$h/hookslow" ]; then sleep 3; fi
if [ -f "$h/hookbig" ]; then head -c 2000000 /dev/zero | tr '\0' ' '; exit 0; fi
cat "$h/hookout" 2>/dev/null
exit "$(cat "$h/hookcode" 2>/dev/null || echo 0)"
