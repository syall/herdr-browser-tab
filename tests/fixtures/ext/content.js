// The test sets <html data-cmd='{"id": n, "op": ...}'> from the page; this asks the background to run it and
// writes the answer to <html data-res-n>. data-ext-runs counts how many copies of this script ran in the page.
const root = document.documentElement;
root.dataset.extRuns = String(Number(root.dataset.extRuns || 0) + 1);
const seen = new Set();
function check() {
  let cmd;
  try { cmd = JSON.parse(root.dataset.cmd || "null"); } catch (e) { return; }
  if (!cmd || seen.has(cmd.id)) return;
  seen.add(cmd.id);
  browser.runtime.sendMessage(cmd).then(
    (r) => { root.setAttribute("data-res-" + cmd.id, JSON.stringify(r)); },
    (e) => { root.setAttribute("data-res-" + cmd.id, JSON.stringify({ error: "sendMessage: " + e })); });
}
new MutationObserver(check).observe(root, { attributes: true, attributeFilter: ["data-cmd"] });
check();
