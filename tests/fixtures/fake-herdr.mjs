// A fake "herdr" for mod.test.mjs: one space with one tab, files in memory, the helper's commands answered.
import { world, setFocus, makeHandle } from "./fake-world.mjs";

export const HOME = "/fake-home";

export function home() { return HOME; }
export function checking() { return false; }
export function keys() { return []; }
// pane.focus makes that pane Herdr's focused one and, at worst, moves the keyboard to Herdr's pane at once.
export function run(action, args) {
  world.ran = (world.ran ?? []).concat({ action, args });
  if (action === "pane.focus") { world.herdrPane = args?.pane ?? null; setFocus(makeHandle("herdr-pane"), world.cx); }
}
export function panes() { return world.panes ?? []; }
export function theme() { return new Proxy({}, { get: () => "color" }); }
export function window() { return { visible: true }; }
export function focused() { return { space: world.space.id, tab: world.shownTab, pane: world.herdrPane ?? null }; }
export function spaces() { return world.spaces ?? [world.space]; }
export function nextCommand() { return new Promise(() => {}); }
export function watchFolder() { return new Promise(() => {}); }

export async function readTextFile(path) {
  if (!world.files.has(path)) throw new Error("no such file: " + path);
  return world.files.get(path);
}

// world.writeGate, when set, holds every write until it resolves.
export async function writeTextFile(path, body) { if (world.writeGate) await world.writeGate; world.files.set(path, body); }

// The mod's start(): mkdir, id -u, stat of its five folders, test -d of the helper, open; later pgrep for the
// helper, which answers from world.pgrepCode (0 found, 1 none, else an error; 0 when unset). stat answers
// world.statOut when set; mv moves a file in world.files unless world.mvCode is set.
export async function exec(cmd, args) {
  world.execs = (world.execs ?? []).concat({ cmd, args });
  if (cmd === "/usr/bin/pgrep") return { code: world.pgrepCode ?? 0, stdout: "" };
  if (cmd === "/usr/bin/id") return { code: 0, stdout: "501\n" };
  if (cmd === "/usr/bin/stat") return { code: 0, stdout: world.statOut ?? args.slice(2).map(() => "501 Directory").join("\n") + "\n" };
  if (cmd === "/bin/mv") {
    if (world.mvCode) return { code: world.mvCode, stdout: "" };
    const [from, to] = args.slice(-2);
    world.files.set(to, world.files.get(from));
    world.files.delete(from);
  }
  return { code: 0, stdout: "" };
}
