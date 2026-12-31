// Tests of mod/browser-tab/lib.js. Runs under node, or the system jsc (`jsc -m`).
import { spaceKey, toUrl, openable, chromeArgs, rectOk, globalBindings, allowedAction, pushCmd } from "../mod/browser-tab/lib.js";
import * as lib from "../mod/browser-tab/lib.js";

const say = globalThis.console?.log ?? globalThis.print;
let pass = 0, fail = 0;
function ok(cond, name) {
  if (cond) { pass++; } else { fail++; say(`FAIL ${name}`); }
}
const show = (v) => JSON.stringify(v);

// R3: space keys
ok(spaceKey("sp1") === "sp1", "key sp1");
ok(spaceKey("spf0bcb3987a9b60f0e1abc754c9f0483f") === "spf0bcb3987a9b60f0e1abc754c9f0483f", "key real id");
ok(spaceKey("mac-mini/sp_2") === "mac-mini@sp_2", "remote key");
ok(spaceKey("a".repeat(64)) === "a".repeat(64), "64-char part");
const hostileKeys = ["", ".", "..", "a/../b", "/abs", "../x", "-x", "--help", "a b", "a\nb", "a".repeat(65), "sp1/",
  "m/sp1/x", "m/", "/sp1", "@x", "x@", "a@b@c", "é", "sp1;rm", "sp1\u0000", "m@x", "m/-x", null, 7];
for (const k of hostileKeys) ok(spaceKey(k) === null, `hostile key ${show(k)} refused`);

// R5: address bar
const refused = ["javascript:alert(1)", "JavaScript:alert(1)", " javascript:x", "file:///etc/hosts", "FILE:///x",
  "data:text/html,x", "blob:https://a/x", "view-source:https://a", "about:config", "ftp://a", "intent://a",
  "slack://x", "https://", "http:///x", "https://a b", "https://a\u0000b", "-https://a", "", "   ", "\t",
  "https://user@evil.test", "mailto:x@example.test", "//example.test",
  "https://%", "https://a%", "https://a%zz", "https://a%2", "https://%4", "a%zz.test",
  "https://a:0", "https://a:00000", "https://a:65536", "https://a:99999", "example.test:0", "localhost:70000",
  "http://127.0.0.1:65536/x"];
for (const t of refused) {
  const r = toUrl(t);
  ok(r.url === undefined && typeof r.error === "string", `address ${show(t)} refused (got ${show(r)})`);
}
const kept = [["HTTPS://Example.test", "https://Example.test"], ["  example.test  ", "https://example.test"],
  ["localhost:3000", "http://localhost:3000"], ["127.0.0.1", "http://127.0.0.1"], ["about:blank", "about:blank"],
  ["ABOUT:BLANK", "about:blank"], ["http://example.test/a?b#c", "http://example.test/a?b#c"],
  ["example.test:8443/x", "https://example.test:8443/x"], ["localhost", "http://localhost"],
  ["127.0.0.1:8080/p", "http://127.0.0.1:8080/p"], ["https://a:65535", "https://a:65535"], ["localhost:1", "http://localhost:1"],
  ["https://a%41b", "https://a%41b"], ["https://a/%zz", "https://a/%zz"]];
for (const [t, want] of kept) ok(toUrl(t).url === want, `address ${show(t)} -> ${want} (got ${show(toUrl(t))})`);

// R12: Open in Chrome
ok(show(chromeArgs("https://example.test/x")) === show(["-a", "Google Chrome", "https://example.test/x"]), "chrome argv");
for (const u of ["javascript:alert(1)", "file:///etc/hosts", "about:blank", "https://", "https://a b", "-https://a",
  "--help", "chrome://settings", "https://a\nb", "https://%", "https://a:0", "https://a:65536", null])
  ok(chromeArgs(u) === null && !openable(u), `chrome refuses ${show(u)}`);

// R14: geometry
ok(rectOk({ x: 0, y: 0, w: 100, h: 50 }), "rect ok");
ok(rectOk({ x: -100000, y: 100000, w: 20000, h: 1 }), "rect bounds ok");
for (const r of [null, {}, { x: NaN, y: 0, w: 1, h: 1 }, { x: 1e9, y: 0, w: 1, h: 1 }, { x: 0, y: 0, w: -5, h: 1 },
  { x: 0, y: 0, w: 0, h: 1 }, { x: 0, y: 0, w: 1, h: 20001 }, { x: "1", y: 0, w: 1, h: 1 }, { x: 0, y: Infinity, w: 1, h: 1 }])
  ok(!rectOk(r), `rect ${show(r)} refused`);

// R8/R14: bindings
const keys = [
  { section: "global", keys: "cmd-t", action: "my-tabs.new-tab" },
  { section: "global", keys: "cmd-1", action: "tab.select:1" },
  { section: "terminal", keys: "cmd-k", action: "terminal.clear" },
  { section: "global", keys: "cmd-x", action: "app.quit;rm" },
  { section: "global", keys: "cmd-y", action: "../x" },
  { section: "global", keys: "x".repeat(65), action: "app.quit" },
  { section: "global", keys: "cmd-n", action: "{\"command\":\"space.new\"}" },
];
ok(show(globalBindings(keys)) === show([{ keys: "cmd-t", action: "my-tabs.new-tab" }, { keys: "cmd-1", action: "tab.select:1" }]),
  `global bindings filtered (got ${show(globalBindings(keys))})`);
const many = Array.from({ length: 501 }, (_, i) => ({ section: "global", keys: `f${i}`, action: "app.help" }));
ok(globalBindings(many).length === 500, "501 bindings: 500 used");
ok(allowedAction("my-tabs.new-tab", keys), "own action allowed");
for (const a of ["app.quit", "app.quit;rm", "../x", "terminal.clear", "", null])
  ok(!allowedAction(a, keys), `action ${show(a)} not run`);

// R14: commands keep the last 50
let cmds = [];
for (let i = 1; i <= 60; i++) cmds = pushCmd(cmds, i, { t: "reload" });
ok(cmds.length === 50 && cmds[0].n === 11 && cmds[49].n === 60, "last 50 commands kept");

// R5: the address field follows the shown page tab
const A = { id: "t1", url: "https://a.test/" }, B = { id: "t2", url: "https://b.test/x" };
const sync = (...a) => (typeof lib.addressSync === "function" ? lib.addressSync(...a) : { missing: true });
const syncCases = [
  ["first tab", [null, A, false, ""], { seen: A, text: "https://a.test/" }],
  ["same tab, same URL", [A, A, false, "https://a.test/"], { seen: A, text: null }],
  ["another tab", [A, B, false, "https://a.test/"], { seen: B, text: "https://b.test/x" }],
  ["another tab while editing", [A, B, true, "typed"], { seen: B, text: "https://b.test/x" }],
  ["same tab, new URL", [A, { id: "t1", url: "https://a.test/next" }, false, "https://a.test/"], { seen: { id: "t1", url: "https://a.test/next" }, text: "https://a.test/next" }],
  ["same tab, new URL while editing", [A, { id: "t1", url: "https://a.test/next" }, true, "typed"], { seen: A, text: null }],
  ["blank tab", [A, { id: "t3", url: "about:blank" }, false, "https://a.test/"], { seen: { id: "t3", url: "about:blank" }, text: "" }],
  ["no tab", [A, null, false, "typed"], { seen: A, text: null }],
  ["edit ended without a submit", [A, A, false, "typed"], { seen: A, text: "https://a.test/" }],
  ["blank tab, edit ended", [{ id: "t3", url: "about:blank" }, { id: "t3", url: "about:blank" }, false, "x"], { seen: { id: "t3", url: "about:blank" }, text: "" }],
  ["still editing", [A, A, true, "typed"], { seen: A, text: null }],
  ["submitted, not started yet", [{ ...A, sent: true }, A, false, "c.test"], { seen: { ...A, sent: true }, text: null }],
  ["submitted the same URL, now loading", [{ ...A, sent: true }, { ...A, loading: true }, false, "a.test"], { seen: A, text: "https://a.test/" }],
  ["submitted, new URL", [{ ...A, sent: true }, { id: "t1", url: "https://c.test/", loading: true }, false, "c.test"], { seen: { id: "t1", url: "https://c.test/" }, text: "https://c.test/" }],
];
for (const [name, args, want] of syncCases) {
  const got = sync(...args);
  ok(show(got) === show(want), `addressSync ${name} -> ${show(want)} (got ${show(got)})`);
}

// R7: the hidden screen says why
const hidden = (f) => (typeof lib.hiddenText === "function" ? lib.hiddenText(f) : undefined);
ok(hidden({ stale: false, moving: false }) === "Page hidden: click here to show it", "hidden: click here");
ok(hidden({ stale: true, moving: false }) === "Page hidden: move the pointer here to show it", "hidden: stale origin");
ok(hidden({ stale: false, moving: true }) === "Page hidden while the window moves", "hidden: window moving");
ok(hidden({ stale: true, moving: true }) === "Page hidden while the window moves", "hidden: moving wins over stale");

say(`lib: ${pass} passed, ${fail} failed`);
if (fail) throw new Error("lib tests failed");
