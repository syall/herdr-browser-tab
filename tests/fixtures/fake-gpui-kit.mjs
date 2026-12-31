// A fake "gpui-kit" for mod.test.mjs: elements record their id, children and listeners in call order.
import { world } from "./fake-world.mjs";

export class View {}

export class El {
  constructor(kind) {
    this.kind = kind;
    this.kids = [];
    // Pointer listeners in the order they were added: { type: "down" | "up" | "click", button?, fn }.
    this.listeners = [];
    this.handlers = {};
  }
  id(v) { this.elId = v; return this; }
  child(c) { if (c !== undefined && c !== null) this.kids.push(c); return this; }
  children(list) { for (const c of list ?? []) this.child(c); return this; }
  when(cond, fn) { if (cond) fn(this.self); return this; }
  on_click(fn) { this.listeners.push({ type: "click", fn }); return this; }
  on_mouse_down(button, fn) { this.listeners.push({ type: "down", button, fn }); return this; }
  on_mouse_up(button, fn) { this.listeners.push({ type: "up", button, fn }); return this; }
  on_window_mouse_move(fn) { this.handlers.move = fn; return this; }
  on_size_change(fn) { this.handlers.size = fn; return this; }
  on_key_down(fn) { this.handlers.key = fn; return this; }
  track_focus(h) { this.focusHandle = h; return this; }
  hover() { return this; }
}

// Any other builder method (styles) is accepted and returns the element.
export function element(kind) {
  const el = new El(kind);
  const p = new Proxy(el, {
    get(t, k) {
      if (k in t) { const v = t[k]; return typeof v === "function" ? (...a) => { const r = v.apply(t, a); return r === t ? p : r; } : v; }
      return () => p;
    },
  });
  el.self = p;
  return p;
}

export function div() { return element("div"); }

export { world };
