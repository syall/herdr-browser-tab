// Runs the content script's commands: native messages one-shot or over a port, ports held open, tab calls.
const held = [];

function connect(host, msg, keep) {
  return new Promise((resolve) => {
    const port = browser.runtime.connectNative(host);
    let done = false;
    const finish = (r) => { if (!done) { done = true; resolve(r); } };
    port.onMessage.addListener((v) => {
      finish({ ok: v });
      if (keep) held.push(port); else port.disconnect();
    });
    port.onDisconnect.addListener((p) => {
      const err = (p && p.error) || browser.runtime.lastError;
      finish({ disconnected: true, error: String((err && err.message) || err || "") });
    });
    if (msg !== undefined) port.postMessage(msg);
  });
}

async function run(m) {
  switch (m.op) {
    case "send":
      return { ok: await browser.runtime.sendNativeMessage(m.host, m.msg) };
    case "connect":
      return await connect(m.host, m.msg, false);
    case "hold": {
      // Opens m.n ports to a host that never answers; after a second, counts those already disconnected.
      const results = [];
      for (let i = 0; i < m.n; i++) {
        const port = browser.runtime.connectNative(m.host);
        const r = { disconnected: false };
        port.onDisconnect.addListener(() => { r.disconnected = true; });
        port.postMessage(m.msg);
        held.push(port);
        results.push(r);
      }
      await new Promise((r) => setTimeout(r, 1500));
      return { ok: results.filter((r) => r.disconnected).length };
    }
    case "post": {
      // Sends m.msg, or a string of m.size bytes, on every held port.
      const msg = m.size ? "x".repeat(m.size) : m.msg;
      held.forEach((p) => p.postMessage(msg));
      return { ok: held.length };
    }
    case "release":
      held.splice(0).forEach((p) => p.disconnect());
      return { ok: true };
    case "tabs": {
      const tabs = await browser.tabs.query({});
      return { ok: tabs.map((t) => ({ active: t.active, url: t.url, index: t.index })) };
    }
    case "create": {
      const t = await browser.tabs.create({ url: m.url });
      return { ok: t.url || "created" };
    }
    case "update": {
      const [t] = await browser.tabs.query({ active: true });
      await browser.tabs.update(t.id, { url: m.url });
      return { ok: true };
    }
  }
  return { error: "unknown op" };
}

browser.runtime.onMessage.addListener((m) => run(m).catch((e) => ({ error: String((e && e.message) || e) })));
