// Cmd-click on a web address in a terminal: it opens in a new page tab of that terminal's space's Browser tab,
// which is then shown. A space without a Browser tab, and any other link, goes to the next handler.
import { exec, writeTextFile, run, spaces, panes, home } from "herdr";
import { spaceKey, toUrl, openable } from "./lib.js";

function askName() {
  const a = "abcdefghijklmnopqrstuvwxyz0123456789";
  let s = "";
  for (let i = 0; i < 16; i++) s += a[Math.floor(Math.random() * a.length)];
  return s;
}

export async function handleLink(click) {
  const link = click?.link;
  if (link?.kind !== "url") return "pass";
  const r = toUrl(link.url);
  if (r.error || !openable(r.url)) return "pass";
  const id = click?.source?.space;
  const space = typeof id === "string" ? spaces().find((s) => s.id === id) : null;
  const key = space ? spaceKey(space.id) : null;
  if (!key) return "pass";
  const tabIds = new Set(space.tabs.map((t) => t.id));
  const pane = panes().find((p) => p.mod === "browser-tab" && tabIds.has(p.tab));
  if (!pane) return "pass";
  // The same folder rule as the Browser tab's own: each made 0700, and refused when a symlink or someone else's.
  const root = home() + "/.local/state/herdr-browser-tab";
  const ask = `${root}/spaces/${key}/ask`;
  try {
    await exec("/bin/mkdir", ["-p", home() + "/.local/state"]);
    const dirs = [root, `${root}/spaces`, `${root}/spaces/${key}`, ask];
    await exec("/bin/mkdir", ["-m", "700", ...dirs]);
    const uid = (await exec("/usr/bin/id", ["-u"])).stdout.trim();
    const st = await exec("/usr/bin/stat", ["-f", "%u %HT", ...dirs]);
    if (st.code !== 0 || st.stdout.trim().split("\n").some((l) => l !== `${uid} Directory`)) return "pass";
    const name = askName();
    const tmp = `${ask}/.${name}.json`;
    await writeTextFile(tmp, JSON.stringify({ op: "open", url: r.url }), null);
    if ((await exec("/bin/mv", ["-f", "--", tmp, `${ask}/${name}.json`])).code !== 0) return "pass";
  } catch (e) {
    return "pass";
  }
  run("space.select", { id: space.id });
  run("tab.select", { id: pane.tab });
  return "handled";
}
