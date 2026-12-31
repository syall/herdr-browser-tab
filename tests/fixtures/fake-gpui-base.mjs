// A fake "gpui-base" for mod.test.mjs: flex elements and an input state with one value and focus events.
import { element } from "./fake-gpui-kit.mjs";
import { setFocus, world } from "./fake-world.mjs";

export function v_flex() { return element("v_flex"); }
export function h_flex() { return element("h_flex"); }

export const InputState = {
  new(opts) {
    const ev = { focus: [], blur: [], submit: [], change: [], paste_other: [] };
    const s = {
      opts, text: "", name: "address",
      value() { return s.text; },
      set_value(v) { s.text = String(v); },
      on(e, fn) { ev[e].push(fn); return true; },
      focus() { setFocus(s, world.cx); },
      blur() { if (world.focusOwner === s) setFocus(null, world.cx); },
      onFocus(cx) { for (const f of ev.focus) f({}, cx); },
      onBlur(cx) { for (const f of ev.blur) f({}, cx); },
      submit() { for (const f of ev.submit) f({}, world.cx); },
      type(text) { s.text = text; for (const f of ev.change) f({}, world.cx); },
    };
    return s;
  },
};

export const Input = { new(state) { const el = element("input"); el.state = state; return el; } };
