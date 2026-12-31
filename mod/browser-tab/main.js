// The Browser tab: toolbar, page-tab strip and the page area. The page itself is drawn by HerdrBrowserTab.app in a
// panel over the page area; this copy tells it where that is and what to do through its input file.
import { View, div } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import {
  exec, writeTextFile, readTextFile, watchFolder, run, keys, focused, window as herdrWindow, spaces, panes, theme, checking,
  home, nextCommand,
} from "herdr";
import { spaceKey, toUrl, chromeArgs, rectOk, globalBindings, allowedAction, pushCmd, addressSync, hiddenText } from "./lib.js";

function copyName() {
  const a = "abcdefghijklmnopqrstuvwxyz0123456789";
  let s = "";
  for (let i = 0; i < 16; i++) s += a[Math.floor(Math.random() * a.length)];
  return s;
}

const near = (a, b) => a && b && ["x", "y", "w", "h"].every((k) => Math.abs(a[k] - b[k]) < 0.01);

export default class BrowserTab extends View {
  init(_props, cx) {
    this.h = cx.focus_handle();
    this.addr = InputState.new({ placeholder: "Type a web address" });
    this.addrFocused = false;
    this.seen = null;
    this.addr.on("submit", (_e, cx) => this.go(cx));
    this.addr.on("focus", (_e, cx) => { this.addrFocused = true; this.report(cx); });
    this.addr.on("blur", (_e, cx) => { this.addrFocused = false; this.syncAddress(); this.report(cx); });
    this.copy = copyName();
    this.tab = null;
    this.n = 0;
    this.cmds = [];
    this.st = null;
    this.outDone = null;
    this.lastText = null;
    this.page = null;
    this.stale = true;
    this.wasShown = false;
    this.problem = null;
    this.ready = false;
    this.beats = 0;
    if (checking()) return;
    cx.timer.every(5000, (cx) => { if (this.ready) { this.write(cx, true); cx.spawn(async () => this.keepHelper()); } });
    cx.timer.every(1000, (cx) => { if (this.ready) this.read(cx); });
    cx.spawn(async (cx) => {
      for (;;) {
        if (this.ready) { try { await watchFolder(this.dir); } catch (e) { await this.pause(cx); } this.read(cx); }
        else await this.pause(cx);
      }
    });
    cx.spawn(async (cx) => {
      for (;;) { const c = await nextCommand(); if (c === "focus") { this.h.focus(); this.report(cx); } }
    });
  }

  // A tab mod has no pane prop, and init can run while another tab is focused (a new tab, a reload). A copy is
  // drawn only while its tab is the one shown, so its first render names its tab.
  bind(cx) {
    this.tab = focused()?.tab ?? null;
    const space = spaces().find((s) => s.tabs.some((t) => t.id === this.tab));
    this.key = space ? spaceKey(space.id) : null;
    if (!this.key) { this.problem = "This space can't have a browser"; return; }
    this.root = home() + "/.local/state/herdr-browser-tab";
    this.dir = `${this.root}/spaces/${this.key}`;
    this.input = `${this.root}/run/in/${this.copy}.json`;
    cx.spawn(async (cx) => { await this.start(cx); cx.notify(); });
  }

  pause(cx) {
    return new Promise((resolve) => cx.timer.after(1000, () => resolve()));
  }

  // R15: our folders are made 0700 and refused when a symlink or someone else's.
  async start(cx) {
    const r = this.root;
    try {
      await exec("/bin/mkdir", ["-p", home() + "/.local/state"]);
      const dirs = [r, `${r}/run`, `${r}/run/in`, `${r}/spaces`, this.dir];
      await exec("/bin/mkdir", ["-m", "700", ...dirs]);
      const uid = (await exec("/usr/bin/id", ["-u"])).stdout.trim();
      const st = await exec("/usr/bin/stat", ["-f", "%u %HT", ...dirs]);
      const bad = st.code !== 0 || st.stdout.trim().split("\n").some((l) => l !== `${uid} Directory`);
      if (bad) { this.problem = "The browser's state folder is not private (a symlink or someone else's)"; return; }
      const app = home() + "/.local/share/herdr-browser-tab/HerdrBrowserTab.app";
      if ((await exec("/bin/test", ["-d", app])).code !== 0) { this.problem = "Helper not installed (run install.sh)"; return; }
      this.uid = uid;
      this.app = app;
      this.ready = true;
      await this.write(cx, true);
      await this.launch();
    } catch (e) {
      this.problem = "The browser could not start: " + String(e?.message ?? e);
    }
  }

  async launch() {
    this.beats = 0;
    await exec("/usr/bin/open", ["-g", "-j", this.app]);
  }

  // A helper that quit is opened again, at most every 6 heartbeats (30 s) so a helper that cannot start is not
  // relaunched in a loop. pgrep exits 1 only when no process matched; an error counts as running. Only the copy
  // whose tab is shown checks, so several Browser tabs do not all reopen it at once.
  async keepHelper() {
    this.beats += 1;
    if (this.beats < 6 || focused()?.tab !== this.tab) return;
    const r = await exec("/usr/bin/pgrep", ["-x", "-U", this.uid, "HerdrBrowserTab"]).catch(() => ({ code: 2 }));
    if (r.code === 1) await this.launch();
  }

  fields() {
    let win = null;
    try { const b = window.bounds(); win = { x: b.x, y: b.y, w: b.width, h: b.height }; } catch (e) { win = this.win ?? null; }
    this.win = win;
    const shown = focused()?.tab === this.tab;
    return {
      v: 1, key: this.key, shown, visible: herdrWindow()?.visible === true,
      focus: this.h.is_focused() || this.addrFocused,
      window: rectOk(win) ? win : null, page: rectOk(this.page) ? this.page : null, stale: this.stale,
      keys: globalBindings(keys()), cmds: this.cmds,
    };
  }

  // Writes the input file when something changed, or as a heartbeat (the helper reads its age from the mtime).
  async write(cx, beat = false, extra = {}) {
    if (!this.ready) return;
    const f = { ...this.fields(), ...extra };
    const text = JSON.stringify(f);
    if (text === this.lastText && !beat) return;
    const body = JSON.stringify({ ...f, at: Date.now() });
    const prev = this.lastWritten ?? null;
    this.lastText = text;
    this.lastWritten = body;
    try { await writeTextFile(this.input, body, prev); } catch (e) {
      this.lastWritten = await readTextFile(this.input).catch(() => null);
      try { await writeTextFile(this.input, body, this.lastWritten); this.lastWritten = body; } catch (e2) { this.lastText = null; }
    }
  }

  report(cx) { if (this.ready) cx.spawn(async (cx) => this.write(cx)); }

  send(cx, t, extra = {}) {
    this.n += 1;
    this.cmds = pushCmd(this.cmds, this.n, { t, ...extra });
    this.report(cx);
  }

  read(cx) {
    cx.spawn(async (cx) => {
      const text = await readTextFile(`${this.dir}/state.json`).catch(() => null);
      let st = null;
      try { st = text ? JSON.parse(text) : null; } catch (e) { st = null; }
      if (st && text !== this.stText) {
        this.stText = text;
        this.st = st;
        if (this.seen?.sent === "wait") this.seen = { ...this.seen, sent: true };
        this.requests(st.out ?? []);
        cx.notify();
      }
      this.syncAddress();
      const shown = focused()?.tab === this.tab;
      if (shown && !this.wasShown) this.h.focus();
      this.wasShown = shown;
      this.write(cx);
    });
  }

  // The helper's requests: run a Herdr binding (only one of this copy's own) or focus the address field.
  requests(out) {
    const top = out.reduce((m, o) => Math.max(m, o.n ?? 0), 0);
    if (this.outDone === null || top < this.outDone) { this.outDone = top; return; }
    for (const o of out) {
      if (!(o.n > this.outDone)) continue;
      this.outDone = o.n;
      if (typeof o.run === "string" && allowedAction(o.run, keys())) { this.h.focus(); run(o.run); }
      else if (o.focus === "address") this.addr.focus();
    }
  }

  syncAddress() {
    const r = addressSync(this.seen, this.current(), this.addrFocused, this.addr.value());
    this.seen = r.seen;
    if (r.text !== null) this.addr.set_value(r.text);
  }

  // A press stopped in the page area never reaches Herdr's pane, so in a split tab the mod makes its own pane the
  // focused one. Call it before this.h.focus(): pane.focus may move the keyboard to Herdr's pane.
  focusPane() {
    const mine = panes().filter((p) => p.tab === this.tab && p.mod === "browser-tab");
    if (mine.length === 1 && focused()?.pane !== mine[0].pane) run("pane.focus", { pane: mine[0].pane });
  }

  current() { return this.st?.tabs?.find((t) => t.id === this.st.shown) ?? null; }

  go(cx) {
    const r = toUrl(this.addr.value());
    if (r.error) { this.note = r.error; cx.notify(); return; }
    this.note = null;
    this.send(cx, "nav", { url: r.url });
    if (this.seen) this.seen = { ...this.seen, sent: "wait" };
    this.addr.blur();
    this.h.focus();
  }

  chrome(cx) {
    const url = this.current()?.url;
    const args = chromeArgs(url);
    if (!args) { this.note = "Only web pages open in Chrome"; cx.notify(); return; }
    cx.spawn(async (cx) => {
      const r = await exec("/usr/bin/open", args).catch(() => ({ code: 1 }));
      if (r.code !== 0) cx.open_url(url);
    });
  }

  async close(_cx) {
    if (!this.ready) return;
    await writeTextFile(this.input, JSON.stringify({ ...this.fields(), closed: true }), this.lastWritten ?? null).catch(() => {});
    await exec("/bin/rm", ["-f", "--", this.input]).catch(() => {});
  }

  button(id, label, on, enabled = true) {
    const t = theme();
    return div().id(id).px(8).h(26).rounded(6).flex().items_center().justify_center()
      .text_color(enabled ? t.foreground : t.dim)
      .when(enabled, (el) => el.hover((s) => s.bg(t.hover)).on_click((_e, cx) => on(cx)))
      .child(label);
  }

  render(cx) {
    const t = theme();
    if (!this.tab && !this.problem && !checking()) this.bind(cx);
    if (this.problem || checking()) {
      return v_flex().id("root").size_full().bg(t.surface).items_center().justify_center().text_color(t.muted)
        .child(this.problem ?? "Browser");
    }
    const st = this.st;
    const cur = this.current();
    const status = this.note ?? st?.status ?? (this.ready ? "Starting…" : "");
    const showing = st && st.shown && focused()?.tab === this.tab;
    this.report(cx);
    return v_flex().id("root").size_full().bg(t.surface).track_focus(this.h)
      .on_key_down((e, cx) => {
        if (e.keystroke === "cmd-l") { this.addr.focus(); cx.stop_propagation(); }
      })
      .child(h_flex().h(38).px(6).gap(4).items_center().bg(t.chrome)
        .child(this.button("back", "‹", (cx) => this.send(cx, "back"), !!st?.canBack))
        .child(this.button("forward", "›", (cx) => this.send(cx, "forward"), !!st?.canForward))
        .child(this.button("reload", cur?.loading ? "×" : "↻", (cx) => this.send(cx, cur?.loading ? "stop" : "reload"), !!cur))
        .child(div().flex_1().child(Input.new(this.addr)))
        .child(this.button("chrome", "Open in Chrome", (cx) => this.chrome(cx), !!chromeArgs(cur?.url))))
      .child(h_flex().h(30).px(6).gap(2).items_center().bg(t.chrome).border_b(1).border_color(t.border)
        .children((st?.tabs ?? []).map((p) => h_flex().id(`tab-${p.id}`).max_w(220).h(24).px(8).gap(6).rounded(6).items_center()
          .bg(p.id === st.shown ? t.selected : t.chrome).hover((s) => s.bg(t.hover))
          .on_click((_e, cx) => this.send(cx, "showTab", { id: p.id }))
          .child(div().flex_1().truncate().text_size(12).text_color(p.id === st.shown ? t.foreground : t.muted).child(p.title || "New tab"))
          .child(div().id(`close-${p.id}`).text_color(t.dim).hover((s) => s.text_color(t.foreground))
            .on_click((_e, cx) => { cx.stop_propagation(); this.send(cx, "closeTab", { id: p.id }); }).child("×"))))
        .child(this.button("new", "+", (cx) => this.send(cx, "newTab"))))
      .when(!!status, (el) => el.child(div().h(22).px(10).text_size(12).text_color(t.muted).bg(t.chrome).truncate().child(status)))
      .child(div().id("page").flex_1().w_full().relative().bg(t.background)
        .on_size_change((size, cx) => {
          // A new size moves nothing we can see yet: the origin is stale until the next pointer move.
          this.page = { x: this.page?.x ?? 0, y: this.page?.y ?? 0, w: size.width, h: size.height };
          this.stale = true;
          this.report(cx);
        })
        .on_window_mouse_move((e, cx) => {
          const x = e.position.x - e.local_position.x, y = e.position.y - e.local_position.y;
          const next = { x, y, w: this.page?.w ?? e.bounds?.width ?? 0, h: this.page?.h ?? e.bounds?.height ?? 0 };
          if (this.stale || !near(next, this.page)) { this.page = next; this.stale = false; this.report(cx); }
        })
        // Herdr's pane takes the keyboard when a mod pane is clicked, so the press and the release stop here. The
        // focus is taken on the press: stopping the press also disarms this element's own on_click.
        .on_mouse_down("left", (_e, cx) => { cx.stop_propagation(); this.focusPane(); this.h.focus(); this.report(cx); })
        .on_mouse_up("left", (_e, cx) => cx.stop_propagation())
        .child(v_flex().size_full().items_center().justify_center().gap(6).text_color(t.muted)
          .child(div().text_size(15).text_color(t.foreground).child(cur?.title ?? ""))
          .child(div().text_size(12).child(showing ? hiddenText({ stale: this.stale || !rectOk(this.page), moving: !!st?.stale }) : ""))));
  }
}
