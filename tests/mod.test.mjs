// Tests of mod/browser-tab/main.js and link.js against fake gpui-kit, gpui-base and herdr modules (fixtures/fake-*).
// mod.sh copies them next to this file with their imports pointed at the fakes; run it through mod.sh.
import BrowserTab from "./main.js";
import { world, setFocus, makeHandle, makeCx, runTimers } from "./fake-world.mjs";
import { HOME } from "./fake-herdr.mjs";
import { handleLink } from "./link.js";
import { toUrl } from "./lib.js";

const say = globalThis.console?.log ?? globalThis.print;
let pass = 0, fail = 0;
function ok(cond, name) {
  if (cond) { pass++; } else { fail++; say(`FAIL ${name}`); }
}
const show = (v) => JSON.stringify(v);
const flush = async () => { for (let i = 0; i < 50; i++) await null; };

const STATE = `${HOME}/.local/state/herdr-browser-tab/spaces/sp1/state.json`;
const IN = `${HOME}/.local/state/herdr-browser-tab/run/in/`;

const tabs = (shown, t1url = "https://a.test/", extra = []) => ({
  v: 1, shown, stale: false, out: [], canBack: false, canForward: false, status: "",
  tabs: [{ id: "t1", title: "A", url: t1url, loading: false }, { id: "t2", title: "B", url: "https://b.test/x", loading: false }, ...extra],
});

function find(el, pred) {
  if (!el || typeof el !== "object") return null;
  if (pred(el)) return el;
  for (const k of el.kids ?? []) { const r = find(k, pred); if (r) return r; }
  return null;
}
function texts(el, out = []) {
  if (typeof el === "string") out.push(el);
  else for (const k of el?.kids ?? []) texts(k, out);
  return out;
}
function lastInput() {
  const k = [...world.files.keys()].filter((p) => p.startsWith(IN));
  return k.length ? JSON.parse(world.files.get(k[k.length - 1])) : null;
}

async function mount(st) {
  world.files.clear();
  world.focusOwner = null;
  world.timers = [];
  world.shownTab = "tab1";
  world.errors = [];
  world.panes = [];
  world.herdrPane = null;
  world.ran = [];
  world.execs = [];
  world.pgrepCode = 0;
  const cx = makeCx();
  const v = new BrowserTab();
  v.init({}, cx);
  v.render(cx);
  await flush();
  const m = { v, cx, tree: null };
  m.state = async (s) => { world.files.set(STATE, JSON.stringify(s)); v.read(cx); await flush(); m.tree = v.render(cx); await flush(); };
  m.render = async () => { m.tree = v.render(cx); await flush(); };
  m.page = () => find(m.tree, (e) => e.elId === "page");
  m.addr = () => find(m.tree, (e) => e.kind === "input")?.state;
  m.hidden = () => texts(m.page()).join(" | ");
  m.place = async (size = { width: 600, height: 400 }) => {
    m.page().handlers.size(size, cx);
    m.page().handlers.move({ position: { x: 310, y: 170 }, local_position: { x: 10, y: 10 } }, cx);
    await flush();
    await m.render();
  };
  await m.state(st);
  return m;
}

// A press then a release on the page area, dispatched the GPUI way: innermost element first, propagation checked
// after each listener, and an element's click armed by its own press listener and fired by its own release
// listener, each running after the user's.
// `herdr` is when Herdr's pane, outside the mod, takes the keyboard: on the press, on the release, or deferred.
async function click(m, herdr) {
  const page = m.page();
  const path = [page.kids[0], page, m.tree];
  const pane = makeHandle("herdr-pane");
  const later = [];
  const armed = [];
  world.stopped = false;
  for (const el of path) {
    for (const l of el.listeners.filter((l) => l.type === "down" && l.button === "left")) {
      l.fn({ position: { x: 320, y: 180 } }, m.cx);
      if (world.stopped) break;
    }
    if (world.stopped) break;
    if (el.listeners.some((l) => l.type === "click")) armed.push(el);
  }
  if (!world.stopped && herdr === "press") setFocus(pane, m.cx);
  if (!world.stopped && herdr === "deferred") later.push(() => setFocus(pane, m.cx));
  world.stopped = false;
  for (const el of path) {
    const ups = el.listeners.filter((l) => l.type === "up" && l.button === "left");
    const clicks = armed.includes(el) ? el.listeners.filter((l) => l.type === "click") : [];
    for (const l of [...ups, ...clicks]) {
      l.fn({ position: { x: 320, y: 180 } }, m.cx);
      if (world.stopped) break;
    }
    if (world.stopped) break;
  }
  if (!world.stopped && herdr === "release") setFocus(pane, m.cx);
  await flush();
  for (const f of later) f();
  runTimers(1000);
  await flush();
  await m.render();
}

// B1: the address bar follows the shown page tab.
{
  const m = await mount(tabs("t1"));
  ok(m.addr()?.value() === "https://a.test/", `address shows the shown tab's URL (got ${show(m.addr()?.value())})`);
  await m.state(tabs("t2"));
  ok(m.addr()?.value() === "https://b.test/x", `address follows a switch to t2 (got ${show(m.addr()?.value())})`);
  await m.state(tabs("t1"));
  ok(m.addr()?.value() === "https://a.test/", `address follows a switch back to t1 (got ${show(m.addr()?.value())})`);
  await m.state(tabs("t1", "https://a.test/next"));
  ok(m.addr()?.value() === "https://a.test/next", `address follows the page's own navigation (got ${show(m.addr()?.value())})`);
  await m.state(tabs("t3", "https://a.test/next", [{ id: "t3", title: "New tab", url: "about:blank", loading: false }]));
  ok(m.addr()?.value() === "", `a blank tab shows an empty address (got ${show(m.addr()?.value())})`);
  m.addr().focus();
  m.addr().type("typed");
  await m.state(tabs("t2"));
  ok(m.addr()?.value() === "https://b.test/x", `a tab switch while editing shows the new tab's URL (got ${show(m.addr()?.value())})`);
  ok(world.errors.length === 0, `no errors (${show(world.errors)})`);
}

// B1 guard: typed text stays while the same tab's URL changes.
{
  const m = await mount(tabs("t1"));
  m.addr().focus();
  m.addr().type("typed");
  await m.state(tabs("t1", "https://a.test/moved"));
  ok(m.addr()?.value() === "typed", `typed text kept while the shown tab navigates (got ${show(m.addr()?.value())})`);
}

// B2: after an overlay took the keyboard, one click in the page area gives it back to the mod.
for (const herdr of ["press", "release", "deferred"]) {
  const m = await mount(tabs("t1"));
  await m.place();
  ok(lastInput()?.focus === true && lastInput()?.stale === false, `[${herdr}] set-up: shown with the keyboard (${show(lastInput())})`);
  setFocus(makeHandle("overlay"), m.cx);
  await m.render();
  ok(lastInput()?.focus === false, `[${herdr}] set-up: an overlay takes the keyboard`);
  await click(m, herdr);
  ok(world.focusOwner?.name === "mod", `[${herdr}] the click leaves the keyboard on the mod (owner ${world.focusOwner?.name})`);
  ok(lastInput()?.focus === true, `[${herdr}] the click reports focus: true (got ${show(lastInput()?.focus)})`);
  ok(world.errors.length === 0, `[${herdr}] no errors (${show(world.errors)})`);
}

// B3: the hidden screen says why.
{
  const m = await mount(tabs("t1"));
  await m.place();
  setFocus(makeHandle("overlay"), m.cx);
  await m.render();
  ok(m.hidden().includes("Page hidden: click here to show it"), `keyboard elsewhere: click here (got ${show(m.hidden())})`);
  await m.state({ ...tabs("t1"), stale: true });
  ok(m.hidden().includes("Page hidden while the window moves") && !m.hidden().includes("click here"),
    `helper stale: while the window moves (got ${show(m.hidden())})`);
  await m.state(tabs("t1"));
  m.page().handlers.size({ width: 640, height: 380 }, m.cx);
  await m.render();
  ok(m.hidden().includes("Page hidden: move the pointer here to show it") && !m.hidden().includes("click here"),
    `stale origin: move the pointer (got ${show(m.hidden())})`);
}

// The address field goes back to the shown tab's URL when an edit ends without navigating.
{
  const m = await mount(tabs("t1"));
  m.addr().focus();
  m.addr().type("typed");
  m.addr().blur();
  await m.state(tabs("t1"));
  ok(m.addr()?.value() === "https://a.test/", `blur after typing: the tab's URL again (got ${show(m.addr()?.value())})`);
  m.addr().focus();
  m.addr().type("a.test");
  m.addr().submit();
  await m.state(tabs("t1"));
  ok(m.addr()?.value() === "a.test", `a submit the helper has not started keeps its text (got ${show(m.addr()?.value())})`);
  const loading = tabs("t1");
  loading.tabs[0].loading = true;
  await m.state(loading);
  ok(m.addr()?.value() === "https://a.test/", `a submit of the same URL: the tab's URL once it loads (got ${show(m.addr()?.value())})`);
  m.addr().focus();
  m.addr().type("c.test");
  m.addr().submit();
  await m.state(tabs("t1"));
  ok(m.addr()?.value() === "c.test", `a submit of a new URL is not put back before the helper starts it (got ${show(m.addr()?.value())})`);
  const moved = tabs("t1", "https://c.test/");
  moved.tabs[0].loading = true;
  await m.state(moved);
  ok(m.addr()?.value() === "https://c.test/", `then the new URL (got ${show(m.addr()?.value())})`);
  ok(world.errors.length === 0, `no errors (${show(world.errors)})`);
}

// A split tab: a click on the page area makes the mod's pane Herdr's focused pane, and the page still shows.
for (const herdr of ["press", "release", "deferred"]) {
  const m = await mount(tabs("t1"));
  world.panes = [
    { pane: "p-term", tab: "tab1", terminal: "term1", focused: true },
    { pane: "p-mod", tab: "tab1", terminal: null, mod: "browser-tab", focused: false },
  ];
  world.herdrPane = "p-term";
  await m.place();
  setFocus(makeHandle("terminal"), m.cx);
  await m.render();
  await click(m, herdr);
  ok(world.herdrPane === "p-mod", `[split ${herdr}] the click makes the mod's pane Herdr's focused pane (got ${show(world.herdrPane)})`);
  ok(world.focusOwner?.name === "mod", `[split ${herdr}] the keyboard is on the mod (owner ${world.focusOwner?.name})`);
  ok(lastInput()?.focus === true, `[split ${herdr}] the click reports focus: true (got ${show(lastInput()?.focus)})`);
}
{
  const m = await mount(tabs("t1"));
  world.panes = [{ pane: "p-mod", tab: "tab1", terminal: null, mod: "browser-tab", focused: true }];
  world.herdrPane = "p-mod";
  await m.place();
  setFocus(makeHandle("overlay"), m.cx);
  await m.render();
  await click(m, "press");
  ok(!world.ran.some((r) => r.action === "pane.focus"), `one-pane tab: no pane.focus (ran ${show(world.ran)})`);
  ok(lastInput()?.focus === true, `one-pane tab: the click reports focus: true`);
}

// M5: a helper that quit is opened again, at most once per 6 heartbeats, never while one runs or pgrep fails.
{
  const APP = `${HOME}/.local/share/herdr-browser-tab/HerdrBrowserTab.app`;
  const opens = () => world.execs.filter((e) => e.cmd === "/usr/bin/open" && e.args.includes(APP)).length;
  const pgreps = () => world.execs.filter((e) => e.cmd === "/usr/bin/pgrep");
  const beat = async (n = 1) => {
    for (let i = 0; i < n; i++) { for (const t of world.timers.filter((t) => t.every === 5000)) t.fn(world.cx); await flush(); }
  };
  await mount(tabs("t1"));
  ok(opens() === 1, `start opens the helper once (got ${opens()})`);
  world.pgrepCode = 0;
  await beat(12);
  ok(opens() === 1, `no open while the helper runs (got ${opens()})`);
  ok(pgreps().length > 0 && show(pgreps()[0].args) === show(["-x", "-U", "501", "HerdrBrowserTab"]),
    `the heartbeat asks pgrep for this user's helper (got ${show(pgreps()[0])})`);
  world.pgrepCode = 2;
  await beat(12);
  ok(opens() === 1, `no open when pgrep fails (got ${opens()})`);
  world.pgrepCode = 1;
  await beat(1);
  ok(opens() === 2, `the helper gone 30 s after the last open: opened again (got ${opens()})`);
  await beat(5);
  ok(opens() === 2, `not again within 6 beats (got ${opens()})`);
  await beat(1);
  ok(opens() === 3, `again on the 6th beat (got ${opens()})`);
  const last = world.execs.filter((e) => e.cmd === "/usr/bin/open").pop();
  ok(show(last?.args) === show(["-g", "-j", APP]), `the same open -g -j (got ${show(last?.args)})`);
  ok(world.errors.length === 0, `no errors (${show(world.errors)})`);
}
{
  await mount(tabs("t1"));
  world.pgrepCode = 1;
  const opens = () => world.execs.filter((e) => e.cmd === "/usr/bin/open").length;
  for (let i = 0; i < 5; i++) { for (const t of world.timers.filter((t) => t.every === 5000)) t.fn(world.cx); await flush(); }
  ok(opens() === 1, `a helper still starting is not opened twice in the first 5 beats (got ${opens()})`);
}

{
  // A heartbeat while start()'s first write is still pending, before its open: no pgrep, no second open.
  let release;
  world.writeGate = new Promise((r) => { release = r; });
  world.files.clear();
  world.timers = [];
  world.shownTab = "tab1";
  world.errors = [];
  world.execs = [];
  world.pgrepCode = 1;
  const cx = makeCx();
  const v = new BrowserTab();
  v.init({}, cx);
  v.render(cx);
  await flush();
  const opens = () => world.execs.filter((e) => e.cmd === "/usr/bin/open").length;
  const pgreps = () => world.execs.filter((e) => e.cmd === "/usr/bin/pgrep").length;
  ok(v.ready === true && opens() === 0, `start is ready and waiting on its first write (ready ${v.ready}, opens ${opens()})`);
  for (const t of world.timers.filter((t) => t.every === 5000)) t.fn(world.cx);
  await flush();
  world.writeGate = null;
  release();
  await flush();
  ok(pgreps() === 0, `a heartbeat before the first open runs no pgrep (got ${pgreps()})`);
  ok(opens() === 1, `a heartbeat before the first open: the helper is opened once (got ${opens()})`);
}

{
  // Several Browser tabs: only the copy whose tab is shown checks for and reopens a helper that quit.
  await mount(tabs("t1"));
  const opens = () => world.execs.filter((e) => e.cmd === "/usr/bin/open").length;
  const pgreps = () => world.execs.filter((e) => e.cmd === "/usr/bin/pgrep").length;
  const beat = async (n) => {
    for (let i = 0; i < n; i++) { for (const t of world.timers.filter((t) => t.every === 5000)) t.fn(world.cx); await flush(); }
  };
  world.pgrepCode = 1;
  world.shownTab = "tab2";
  await beat(12);
  ok(pgreps() === 0 && opens() === 1, `a copy whose tab is not shown runs no pgrep and no open (pgrep ${pgreps()}, open ${opens()})`);
  world.shownTab = "tab1";
  await beat(1);
  ok(opens() === 2, `shown again, it reopens the helper on the next beat (got ${opens()})`);
}

// Terminal link clicks: an http(s) link of a space with a Browser tab becomes one open ask there, and that tab is
// shown; every other click passes.
{
  const ROOT = `${HOME}/.local/state/herdr-browser-tab/spaces`;
  const A = { id: "spA", tabs: [{ id: "tbA1" }, { id: "tbA2" }] };
  const B = { id: "spB", tabs: [{ id: "tbB1" }] };
  const C = { id: "spC", tabs: [{ id: "tbC1" }] };
  const R = { id: "mac/spR", tabs: [{ id: "mac/tbR1" }] };
  const reset = () => {
    world.files.clear();
    world.ran = [];
    world.execs = [];
    world.statOut = null;
    world.spaces = [A, B, C, R];
    world.shownTab = "tbA1";
    world.panes = [{ pane: "pA", tab: "tbA2", mod: "browser-tab" }, { pane: "pB", tab: "tbB1", mod: "browser-tab" },
      { pane: "pC", tab: "tbC1", mod: null }, { pane: "pR", tab: "mac/tbR1", mod: "browser-tab" }];
  };
  const asks = () => [...world.files.keys()].filter((p) => p.includes("/ask/"));
  const clickOn = (link, space) => handleLink({ link, source: { terminal: "t1", machine: null, cwd: null, pane: null, tab: null, space } });
  const url = (u) => ({ kind: "url", raw: u, url: u });

  reset();
  let r = await clickOn(url("https://example.test/a?q=1"), "spB");
  const made = asks();
  ok(r === "handled" && made.length === 1 && made[0].startsWith(`${ROOT}/spB/ask/`) && /\/[a-z0-9]{16}\.json$/.test(made[0]),
    `a link in space B (A shown) is one ask in B's folder (${r}, ${show(made)})`);
  ok(made.length === 1 && show(JSON.parse(world.files.get(made[0]))) === show({ op: "open", url: "https://example.test/a?q=1" }),
    `the ask opens the link (${made.length && world.files.get(made[0])})`);
  ok(show(world.ran) === show([{ action: "space.select", args: { id: "spB" } }, { action: "tab.select", args: { id: "tbB1" } }]),
    `space B and its Browser tab are shown (${show(world.ran)})`);
  const mk = world.execs.find((e) => e.cmd === "/bin/mkdir" && e.args[0] === "-m");
  ok(mk && mk.args[1] === "700" && mk.args.includes(`${ROOT}/spB/ask`), `the ask folder is made 0700 (${show(mk)})`);

  reset();
  r = await clickOn(url("HTTP://Example.test/"), "mac/spR");
  ok(r === "handled" && asks()[0]?.startsWith(`${ROOT}/mac@spR/ask/`) && JSON.parse(world.files.get(asks()[0])).url === "http://Example.test/",
    `a remote space's link goes to its machine@id folder, scheme lowered (${show(asks())})`);

  const passes = [
    ["a file link", { kind: "file", raw: "/etc/hosts", path: "/etc/hosts" }, "spA"],
    ["mailto:", url("mailto:a@example.test"), "spA"], ["ftp://", url("ftp://example.test/"), "spA"],
    ["javascript:", url("javascript:alert(1)"), "spA"], ["file:", url("file:///etc/passwd"), "spA"],
    ["https:// with no host", url("https://"), "spA"], ["a space in it", url("https://a b"), "spA"],
    ["userinfo", url("https://user@evil.test/"), "spA"], ["a control char", url("https://a.test\n-x"), "spA"],
    ["no link", null, "spA"], ["source.space null", url("https://a.test/"), null], ["an unknown space", url("https://a.test/"), "spZ"],
    ["a space without a Browser tab", url("https://a.test/"), "spC"], ["a space id that is not a string", url("https://a.test/"), 7],
  ];
  for (const [name, link, space] of passes) {
    reset();
    r = await clickOn(link, space);
    ok(r === "pass" && asks().length === 0 && world.ran.length === 0, `${name}: pass, no ask, nothing shown (${r}, ${show(asks())})`);
  }
  reset();
  world.statOut = "501 Directory\n501 Directory\n501 Symbolic Link\n501 Directory\n";
  r = await clickOn(url("https://a.test/"), "spA");
  ok(r === "pass" && asks().length === 0 && world.ran.length === 0, `a state folder that is a symlink: pass, no ask (${r})`);
  reset();
  world.statOut = "501 Directory\n501 Directory\n501 Directory\n0 Directory\n";
  r = await clickOn(url("https://a.test/"), "spA");
  ok(r === "pass" && asks().length === 0, `an ask folder that is someone else's: pass, no ask (${r})`);
  reset();
  world.mvCode = 1;
  r = await clickOn(url("https://a.test/"), "spA");
  world.mvCode = 0;
  ok(r === "pass" && world.ran.length === 0, `an ask that could not be put in place: pass (${r})`);
  world.spaces = null;
}

// The address field's refusals, which the browser-tab command gives with the same text.
{
  const no = "addresses are not opened here";
  for (const [t, why] of [["javascript:alert(1)", `javascript: ${no}`], ["JAVASCRIPT:x", `JAVASCRIPT: ${no}`], ["file:///etc/passwd", `file: ${no}`],
    ["data:text/html,x", `data: ${no}`], ["about:config", `about: ${no}`], ["about:blank#x", `about: ${no}`], ["https://", "That address has no host"],
    ["https://%", "That address has no host"], ["http://a b", "A web address has no spaces or control characters"], ["", "Type a web address"],
    ["https://a.test\n-x", "A web address has no spaces or control characters"]]) {
    ok(toUrl(t).error === why, `toUrl ${show(t)}: ${why} (got ${show(toUrl(t))})`);
  }
}

say(`mod: ${pass} passed, ${fail} failed`);
