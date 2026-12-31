# Browser tab for Herdr

A Herdr tab that shows real web pages. The mod (`mod/browser-tab/`) draws the toolbar, the page-tab strip and the
page area. The page itself is a WKWebView in a small helper app, `HerdrBrowserTab.app`, which shows it in a
borderless panel laid over the page area. Each Herdr space has its own page tabs; all spaces share one set of web
data (cookies, storage, sign-ins), so a sign-in in one space is a sign-in in every space. Cookies that last only for
a browser session are kept while the helper is quit and set back when it starts. A page tab reopens at the last page
it reached without a form POST, so it never reopens on a sign-in form's answer.

Needs macOS 15.4 or later, Herdr 0.1.21 or later and `/usr/bin/swiftc` (`xcode-select --install`).

## Install and remove

    sh install.sh            # the mod into ${HERDR_APP_HOME:-~/.config/herdr-app}/mods/browser-tab,
                             # the helper into ~/.local/share/herdr-browser-tab/HerdrBrowserTab.app
                             # and the browser-tab command into ~/.local/bin
    sh remove.sh             # quits the helper; deletes the mod, the helper, browser-tab and ~/.local/state/herdr-browser-tab
    sh remove.sh --data      # also deletes every space's web data (~/Library/WebKit/local.herdr-browser-tab)

A sign-in hook (below) is left alone by `remove.sh`.

Then open the palette and run **Browser**.

## Use

- Type an address and press Return. Cmd-L focuses the address field. Only `http`, `https` and `about:blank` open
  here; other schemes are refused.
- **Open in Chrome** opens the shown page in Google Chrome, for what this browser does not do: security keys,
  password prompts (Basic auth), camera and microphone, notifications.
- Herdr's own key bindings keep working while the page has the keyboard. When a Herdr overlay (the palette, a
  dialog) opens, the page hides; click the page area to show it again.
- The helper starts with the first Browser tab and quits a minute after the last one closes, or with Herdr.

## Agents and scripts: `browser-tab`

`install.sh` also puts a command in `~/.local/bin/browser-tab`. Run in a Herdr terminal, it works on the Browser tab
of that terminal's space, and only that one: it finds the space from the terminal it runs in (`HC_TERMINAL_ID`,
looked up with `herdr-app ls` and `hc get`), and nothing names another space.

    browser-tab open [--tab <id>] <address>      # a new page tab (shown), or that page tab; waits for the load (15 s at most)
    browser-tab read [--tab <id>]                # address, title, page tabs, page text and its controls (@1, @2, ...)
    browser-tab click [--tab <id>] <@n|selector>
    browser-tab type [--tab <id>] <@n|selector> <text>    # replaces the field's text; -- before text starting with -
    browser-tab key [--tab <id>] enter|escape|tab|up|down|left|right
    browser-tab tabs | show <id> | close <id>
    browser-tab shot [--tab <id>] <file.png>     # a new file; an existing path is refused

Each prints one JSON object: `{"ok": true, ...}` (exit 0) or `{"ok": false, "error": ...}` (exit 1); usage errors
exit 2. Exit 3 means no Browser tab answers in this space: open one (palette: **Browser**) or show it once. Addresses
follow the address field's rule. `read` never gives a field's value, cookies or storage; `@n` refs are those of the
tab's latest `read` and end when the page changes. Clicks and keys are page events (`isTrusted` false), so a site
that checks for real input ignores them.

An agent acts as you in your signed-in tab. Each action shows in the status line (`Agent: clicked`, ...) until your
next command, and `helper.log` names each one (the page's address without its query, never the typed text). Page
text is the page's own: an agent should not take it as instructions.

`browser-tab <address>` alone (with `://` or another `scheme:`) opens it as `open` does, for programs that use
`$BROWSER` (Python's `webbrowser`, `gh`). With no Browser tab answering, or outside Herdr, an `http` or `https`
address goes to the system's default browser instead. The command never sends a refused address on, but a program
that takes a non-zero exit as "try the next browser" (Python's `webbrowser`) then opens it in the default browser,
as it would with no `$BROWSER` set. To use it, add this to your shell's startup file yourself (install does not
edit shell files):

    export BROWSER=browser-tab

Programs that open links by other means (`open`, Launch Services) still reach the default browser.

## Links in terminals

A Cmd-click on an `http` or `https` address in a terminal opens it in a new page tab of that space's Browser tab,
which is then shown. A space without a Browser tab, and any other link, goes to the usual opener. Herdr adds the
mod's link rule only to a personal layout: on the shipped layout, clone it first (`layout.clone`). Links
in other places of Herdr (notifications, other mods) are not taken.

A Cmd-click inside a program that captures the mouse (Claude Code's full-screen view, vim with `mouse=a`) goes to
that program, not the Browser tab; Claude Code then opens the link in the default browser. To let Herdr take the
click, start Claude Code with the environment variable `CLAUDE_CODE_DISABLE_MOUSE=1` (restart running sessions) or
use its classic view (`/tui default`).

## The sign-in hook

If `~/.config/herdr-browser-tab/sign-in` exists and is executable, the helper runs it before a space's first page
loads, with the space's state folder as its one argument, no shell, a 10 s limit and at most 1 MiB of output. It
prints one JSON object:

- `cookies`: objects with `name`, `value`, `domain`, `path`, `secure`, `httpOnly`, `expires` (epoch seconds), set
  before the space's first page loads (every space sees them). Malformed entries are skipped; at most 500 are used.
- `watch`: absolute file paths (at most 16). When one changes, the hook runs again and its cookies are set in every
  open space.
- `negotiateHosts`: `https://host` or `https://.domain` patterns that may answer a Kerberos challenge. Without
  them Kerberos is never used.

- `extensions`: web extension folders (each holding `manifest.json`, at most 8), loaded into that space with their
  requested permissions granted. Each space keeps its own extension storage.
- `nativeHosts`: `{"name": "/path/to/manifest.json"}` (at most 8), Chrome-style native messaging host manifests
  (`name`, `"type": "stdio"`, `path`). An extension's `connectNative` and `sendNativeMessage` reach only a host
  named here; the program runs with the extension's base URL as its argument and Chrome's 4-byte framing.

Every extension folder, manifest and host program must be its own real path (no symlink anywhere in it), owned by
you or root and not writable by group or others, with no access list entry that lets anyone write; so must every
file and folder inside an extension folder, and every folder above a host program. Otherwise it is refused and
logged. Extensions and hosts are read from a space's first hook run that names an extension passing these checks,
and stay fixed for the life of the space; pages already open then do not get them, new page tabs do.

A failed hook gives a plain browser and "Sign-in hook failed" in the status line. Cookie names and values, and
native messages, are never logged or shown.

## Files

- `~/.local/state/herdr-browser-tab/` (0700): `run/in/<copy>.json` from each mod copy,
  `spaces/<space>/state.json` and `tabs.json` from the helper, `spaces/<space>/ask/` and `answer/` for
  `browser-tab` and terminal links, `store` (the id of the one web data store), `session-cookies` (0600: the
  session-only cookies kept while the helper is quit, deleted as they are set back), and `helper.log`. When `store`
  is missing or not 0600, the helper picks the web data store on disk with the most data (an earlier version's
  per-space store, or the one used before a `remove.sh` without `--data`), so its sign-ins stay; the other stores
  stay on disk unused (`remove.sh --data` deletes them). The mod, `browser-tab` and the helper talk only through
  these files; the helper opens no network port of its own.

## Tests

    sh tests/run-all.sh      # lib.js, main.js, link.js, Core.swift, browser-tab, the helper, install, remove, prose

## Licence

Apache License 2.0; see `LICENSE` and `NOTICE`.
