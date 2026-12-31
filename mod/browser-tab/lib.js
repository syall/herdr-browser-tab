// Pure rules for the Browser tab mod: no imports, so tests load this file directly.
// Core.swift applies the same rules again in the helper.

const PART = /^[A-Za-z0-9_][A-Za-z0-9_-]{0,63}$/;
export const KEY = /^[A-Za-z0-9_][A-Za-z0-9_-]{0,63}(@[A-Za-z0-9_][A-Za-z0-9_-]{0,63})?$/;

// A space id from spaces() -> its folder key, or null when refused.
// "<machine>/<id>" becomes "<machine>@<id>"; an "@" in the id itself is refused, so the two never collide.
export function spaceKey(id) {
  if (typeof id !== "string" || id.includes("@")) return null;
  const parts = id.split("/");
  if (parts.length > 2 || !parts.every((p) => PART.test(p))) return null;
  const key = parts.join("@");
  return KEY.test(key) ? key : null;
}

const BAD_CHAR = /[\u0000-\u0020\u007f]/;
// A "%" in a host must start an escape (%41): WebKit gets no URL from "https://%".
const HOST = /^(\[[0-9A-Fa-f:.]+\]|(?:[A-Za-z0-9_~]|%[0-9A-Fa-f]{2})(?:(?:[A-Za-z0-9._~-]|%[0-9A-Fa-f]{2})*(?:[A-Za-z0-9_~]|%[0-9A-Fa-f]{2}))?)(?::(\d{1,5}))?$/;
const LOCAL = /^(localhost|127\.0\.0\.1)(:\d{1,5})?$/i;

function hostOk(h) {
  const m = HOST.exec(h);
  return !!m && (m[2] === undefined || (Number(m[2]) >= 1 && Number(m[2]) <= 65535));
}

function hostOf(rest) {
  const end = rest.search(/[/?#]/);
  return end < 0 ? rest : rest.slice(0, end);
}

// What the person typed in the address field -> { url } or { error }.
export function toUrl(text) {
  const t = String(text ?? "").trim();
  if (!t) return { error: "Type a web address" };
  if (BAD_CHAR.test(t)) return { error: "A web address has no spaces or control characters" };
  if (/^about:blank$/i.test(t)) return { url: "about:blank" };
  const m = /^(https?):\/\/(.*)$/i.exec(t);
  if (m) {
    const host = hostOf(m[2]);
    if (!hostOk(host)) return { error: "That address has no host" };
    return { url: `${m[1].toLowerCase()}://${m[2]}` };
  }
  const host = hostOf(t);
  if (!hostOk(host)) {
    const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(t);
    return { error: scheme ? `${scheme[1]}: addresses are not opened here` : "Not a web address" };
  }
  return { url: (LOCAL.test(host) ? "http://" : "https://") + t };
}

// Only an absolute http(s) URL with a host is opened in Chrome.
export function openable(url) {
  if (typeof url !== "string" || BAD_CHAR.test(url)) return false;
  const m = /^https?:\/\/(.*)$/i.exec(url);
  return !!m && hostOk(hostOf(m[1].replace(/^[^@/?#]*@/, "")));
}

// The argv for Open in Chrome, or null.
export function chromeArgs(url) {
  return openable(url) ? ["-a", "Google Chrome", url] : null;
}

function num(v, lo, hi) {
  return typeof v === "number" && Number.isFinite(v) && v >= lo && v <= hi;
}

// A rect the helper may use: finite, positions within +-100000, sizes within 1..20000.
export function rectOk(r) {
  return !!r && typeof r === "object" && num(r.x, -100000, 100000) && num(r.y, -100000, 100000)
    && num(r.w, 1, 20000) && num(r.h, 1, 20000);
}

export const ACTION = /^[a-z0-9_-]+(\.[a-z0-9_-]+)+(:[A-Za-z0-9_-]+)?$/;

// keys() -> the global bindings the helper takes before the page, at most 500.
export function globalBindings(list) {
  const out = [];
  for (const k of Array.isArray(list) ? list : []) {
    if (out.length >= 500) break;
    if (k?.section !== "global" || typeof k.keys !== "string" || typeof k.action !== "string") continue;
    if (k.keys.length > 64 || !ACTION.test(k.action)) continue;
    out.push({ keys: k.keys, action: k.action });
  }
  return out;
}

// A helper's {run} request is run only when the action is one of this copy's own global bindings.
export function allowedAction(action, list) {
  return typeof action === "string" && globalBindings(list).some((b) => b.action === action);
}

// Adds a numbered command and keeps the last 50.
export function pushCmd(cmds, n, cmd) {
  return [...cmds, { n, ...cmd }].slice(-50);
}

// The text to put in the address field for the shown tab, or null to leave the field as it is. `seen` is the
// {id, url} last put there, with `sent` after a submit: "wait" until a state written after it is read, then true;
// `value` is the field's text. Another tab replaces the field even while it is edited; a new URL of the same tab,
// or text left by an edit that did not navigate, waits until editing ends. A submit keeps its text until its tab
// loads or changes URL.
export function addressSync(seen, cur, editing, value) {
  if (!cur) return { seen, text: null };
  const text = cur.url === "about:blank" ? "" : cur.url;
  const now = { id: cur.id, url: cur.url };
  if (seen?.id !== cur.id) return { seen: now, text };
  if (editing && seen.url !== cur.url) return { seen, text: null };
  if (seen.url !== cur.url) return { seen: now, text };
  if (seen.sent === "wait" || (seen.sent && !cur.loading)) return { seen, text: null };
  if (editing || value === text) return { seen: now, text: null };
  return { seen: now, text };
}

// The hidden screen's second line: "click here" only when a click is what clears it.
export function hiddenText({ stale, moving }) {
  if (moving) return "Page hidden while the window moves";
  if (stale) return "Page hidden: move the pointer here to show it";
  return "Page hidden: click here to show it";
}
