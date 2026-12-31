// Shared state of the fake Herdr and GPUI that mod.test.mjs draws main.js against: files, the one keyboard owner,
// timers, and the element tree of the last render.

export const world = {
  files: new Map(),
  focusOwner: null,
  shownTab: "tab1",
  space: { id: "sp1", tabs: [{ id: "tab1" }] },
  now: 0,
  timers: [],
  stopped: false,
};

// One focus owner per window. An input state is told when it gains or loses the keyboard.
export function setFocus(owner, cx) {
  const prev = world.focusOwner;
  if (prev === owner) return;
  world.focusOwner = owner;
  if (prev?.onBlur) prev.onBlur(cx);
  if (owner?.onFocus) owner.onFocus(cx);
}

export function makeHandle(name) {
  const h = { name, focus() { setFocus(h, world.cx); }, is_focused() { return world.focusOwner === h; }, release() { return true; } };
  return h;
}

export function makeCx() {
  const cx = {
    focus_handle: () => makeHandle("mod"),
    timer: {
      every(ms, fn) { world.timers.push({ at: world.now + ms, every: ms, fn }); },
      after(ms, fn) { world.timers.push({ at: world.now + ms, fn }); },
    },
    spawn(fn) { Promise.resolve().then(() => fn(cx)).catch((e) => { world.errors = (world.errors ?? []).concat(String(e?.stack ?? e)); }); },
    notify() {},
    stop_propagation() { world.stopped = true; },
    propagate() { world.stopped = false; },
    open_url() {},
  };
  world.cx = cx;
  return cx;
}

// Runs the one-shot timers due by now + ms (the every-timers are heartbeats the tests drive by hand).
export function runTimers(ms) {
  world.now += ms;
  const due = world.timers.filter((t) => !t.every && t.at <= world.now);
  world.timers = world.timers.filter((t) => !due.includes(t));
  for (const t of due) t.fn(world.cx);
}

// GPUI's window context, read by main.js as a global.
globalThis.window = { bounds: () => ({ x: 0, y: 33, width: 1728, height: 1084 }) };
