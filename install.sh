#!/bin/sh
# Installs the Browser tab: the mod into Herdr's mods folder and the helper app, compiled here with /usr/bin/swiftc.
#   mod:    ${HERDR_APP_HOME:-~/.config/herdr-app}/mods/browser-tab/
#   helper: ~/.local/share/herdr-browser-tab/HerdrBrowserTab.app (ad-hoc signed by the linker, no quarantine)
#   command: ~/.local/bin/browser-tab
# Safe to run twice; touches nothing else.
set -u
here=$(cd "$(dirname "$0")" && pwd -P) || exit 1
[ "$(uname)" = Darwin ] || { echo "the Browser tab needs macOS" >&2; exit 1; }
[ -x /usr/bin/swiftc ] || { echo "needs /usr/bin/swiftc (xcode-select --install)" >&2; exit 1; }
mods="${HERDR_APP_HOME:-$HOME/.config/herdr-app}/mods/browser-tab"
share="$HOME/.local/share/herdr-browser-tab"
app="$share/HerdrBrowserTab.app"
bin="$HOME/.local/bin"

mkdir -p "$mods" || exit 1
for f in mod.json main.js lib.js link.js; do
  cp "$here/mod/browser-tab/$f" "$mods/$f.new.$$" && mv -f "$mods/$f.new.$$" "$mods/$f" || exit 1
done
echo "installed the mod: $mods"

mkdir -p "$share" || exit 1
tmp="$share/.build.$$"
rm -rf "$tmp"
mkdir -p "$tmp/HerdrBrowserTab.app/Contents/MacOS" || exit 1
cp "$here/helper/Info.plist" "$tmp/HerdrBrowserTab.app/Contents/Info.plist" || exit 1
if ! /usr/bin/swiftc -O -parse-as-library -o "$tmp/HerdrBrowserTab.app/Contents/MacOS/HerdrBrowserTab" \
    "$here/helper/Core.swift" "$here/helper/App.swift" > "$tmp/build.log" 2>&1; then
  tail -20 "$tmp/build.log" >&2; rm -rf "$tmp"; echo "the helper did not build" >&2; exit 1
fi
rm -f "$tmp/build.log"
rm -rf "$app.old"
[ -e "$app" ] && mv "$app" "$app.old"
mv "$tmp/HerdrBrowserTab.app" "$app" && rm -rf "$tmp" "$app.old" || exit 1
echo "installed the helper: $app"

mkdir -p "$bin" || exit 1
if ! /usr/bin/swiftc -O -parse-as-library -o "$bin/.browser-tab.new.$$" "$here/helper/Core.swift" "$here/helper/Cli.swift" > "$share/.cli.log.$$" 2>&1; then
  tail -20 "$share/.cli.log.$$" >&2; rm -f "$share/.cli.log.$$" "$bin/.browser-tab.new.$$"; echo "the browser-tab command did not build" >&2; exit 1
fi
rm -f "$share/.cli.log.$$"
mv -f "$bin/.browser-tab.new.$$" "$bin/browser-tab" || exit 1
echo "installed the command: $bin/browser-tab"
