# Browser tab for Herdr

A Herdr tab that shows real web pages. The mod (`mod/browser-tab/`) draws the toolbar, the page-tab strip and the
page area. The page itself is a WKWebView in a small helper app, `HerdrBrowserTab.app`, which shows it in a
borderless panel laid over the page area. Each Herdr space has its own page tabs and its own web data (cookies,
storage, sign-ins).

Needs macOS 15.4 or later, Herdr 0.1.21 or later and `/usr/bin/swiftc` (`xcode-select --install`).

## Install and remove

    sh install.sh            # the mod into ${HERDR_APP_HOME:-~/.config/herdr-app}/mods/browser-tab,
                             # the helper into ~/.local/share/herdr-browser-tab/HerdrBrowserTab.app
    sh remove.sh             # quits the helper; deletes the mod, the helper and ~/.local/state/herdr-browser-tab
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

## The sign-in hook

If `~/.config/herdr-browser-tab/sign-in` exists and is executable, the helper runs it before a space's first page
loads, with the space's state folder as its one argument, no shell, a 10 s limit and at most 1 MiB of output. It
prints one JSON object:

- `cookies`: objects with `name`, `value`, `domain`, `path`, `secure`, `httpOnly`, `expires` (epoch seconds), set
  in that space before any page loads. Malformed entries are skipped; at most 500 are used.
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
  `spaces/<space>/state.json` and `tabs.json` from the helper, and `helper.log`. The mod and the helper talk only
  through these files; the helper opens no network port of its own.

## Tests

    sh tests/run-all.sh      # lib.js, main.js against fakes, Core.swift, the helper headless, install, remove and the prose

## Licence

Apache License 2.0; see `LICENSE` and `NOTICE`.
