#!/bin/sh
# Removes the Browser tab: quits the helper, deletes the mod, the helper app, the browser-tab command and the state
# folder.
# --data also deletes the helper's WebKit data (cookies, storage and caches of every space).
# Safe to run twice; touches nothing else (a sign-in hook in ~/.config/herdr-browser-tab is left alone).
set -u
case "${1-}" in --data) data=1 ;; "") data=0 ;; *) echo "usage: remove.sh [--data]" >&2; exit 2 ;; esac
mods="${HERDR_APP_HOME:-$HOME/.config/herdr-app}/mods/browser-tab"
app="$HOME/.local/share/herdr-browser-tab/HerdrBrowserTab.app"
state="$HOME/.local/state/herdr-browser-tab"
id=local.herdr-browser-tab

# The helper writes its pid into its lock file; it is signalled only if that pid runs this app's binary.
pid=$(cat "$state/helper.lock" 2>/dev/null | tr -cd '0-9')
if [ -n "$pid" ] && ps -p "$pid" -o comm= 2>/dev/null | grep -q "HerdrBrowserTab.app/Contents/MacOS/HerdrBrowserTab$"; then
  kill "$pid" && echo "quit the helper (pid $pid)"
  sleep 1
fi
gone() { if [ -e "$1" ] || [ -L "$1" ]; then rm -rf "$1" && echo "deleted $1"; fi; }
gone "$mods"
gone "$app"
gone "$HOME/.local/bin/browser-tab"
rmdir "$HOME/.local/share/herdr-browser-tab" 2>/dev/null && echo "deleted $HOME/.local/share/herdr-browser-tab"
gone "$state"
if [ "$data" = 1 ]; then
  gone "$HOME/Library/WebKit/$id"
  gone "$HOME/Library/Caches/$id"
  for d in "$HOME/Library/HTTPStorages/$id" "$HOME/Library/HTTPStorages/$id".*; do gone "$d"; done
fi
echo "removed the Browser tab"
