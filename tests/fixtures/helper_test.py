#!/usr/bin/python3 -I
# The helper driven headless through its files, as helper.sh sets it up: argv = app, wins tool, fake Herdr app, temp.
# Pages come from a 127.0.0.1 fixture server; the sign-in hook is fixtures/hook.sh. The panel is placed far off
# screen (x -30000), so nothing shows.
import hashlib
import json
import os
import random
import re
import shutil
import signal
import stat
import string
import subprocess
import sys
import time
import uuid

APP, WINS, FAKE, T, CLI = sys.argv[1:6]
HERE = os.path.dirname(os.path.abspath(__file__))
passed = failed = 0


def ok(cond, name, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (("\n     | " + str(detail)[-600:]) if detail else ""))


def wait(pred, timeout=10.0, step=0.1):
    end = time.time() + timeout
    while time.time() < end:
        try:
            v = pred()
            if v:
                return v
        except Exception:
            pass
        time.sleep(step)
    return None


class Home:
    def __init__(self, name):
        self.h = os.path.join(T, name)
        os.makedirs(self.h, mode=0o700)
        self.state = self.h + "/state"
        shutil.copy(HERE + "/hook.sh", self.h + "/sign-in")
        os.chmod(self.h + "/sign-in", 0o755)
        self.hook_out({"cookies": []})

    def hook_out(self, obj=None, raw=None, code=0):
        with open(self.h + "/hookout", "w") as f:
            f.write(raw if raw is not None else json.dumps(obj))
        with open(self.h + "/hookcode", "w") as f:
            f.write(str(code))

    def launch(self, idle=30, extra=(), new=False):
        args = ["/usr/bin/open", "-g", "-j"] + (["-n"] if new else []) + [
            "--env", "HERDR_BROWSER_TAB_HOME=" + self.h, "--env", "HERDR_BROWSER_TAB_TEST=1",
            "--env", "HERDR_BROWSER_TAB_IDLE=%s" % idle, "--env", "HERDR_BROWSER_TAB_WATCH_EVERY=1",
            "--env", "HERDR_BROWSER_TAB_NATIVE_WAIT=2",
            "--stderr", self.h + "/stderr.log"]
        for e in extra:
            args += ["--env", e]
        return subprocess.run(args + [APP], capture_output=True)

    def pid(self):
        try:
            p = int(open(self.state + "/helper.lock").read().strip())
            os.kill(p, 0)
            return p
        except Exception:
            return None

    def log(self):
        try:
            return open(self.state + "/helper.log").read()
        except OSError:
            return ""

    def testlog(self):
        try:
            return open(self.h + "/test.log").read()
        except OSError:
            return ""

    def st(self, key):
        try:
            return json.load(open("%s/spaces/%s/state.json" % (self.state, key)))
        except Exception:
            return None

    def stop(self):
        p = self.pid()
        if p:
            os.kill(p, signal.SIGTERM)
            wait(lambda: self.pid() is None, 5)


WINDOW = {"x": -30000, "y": 100, "w": 900, "h": 700}
PAGE = {"x": 0, "y": 60, "w": 900, "h": 640}


class Copy:
    def __init__(self, home, key, name=None, **kw):
        self.home, self.key = home, key
        self.name = name or "".join(random.choice(string.ascii_lowercase + string.digits) for _ in range(16))
        self.n = 0
        self.cmds = []
        self.f = dict(v=1, key=key, shown=True, visible=True, focus=True, window=WINDOW, page=PAGE, stale=False, keys=[], cmds=[])
        self.f.update(kw)
        self.write()

    def write(self, **kw):
        self.f.update(kw)
        self.f["cmds"] = self.cmds[-50:]
        d = self.home.state + "/run/in"
        os.makedirs(d, exist_ok=True)
        tmp = d + "/.tmp-" + self.name
        with open(tmp, "w") as f:
            json.dump(self.f, f)
        os.replace(tmp, d + "/" + self.name + ".json")

    def cmd(self, t, **kw):
        self.n += 1
        self.cmds.append(dict(n=self.n, t=t, **kw))
        self.write()

    def st(self):
        return self.home.st(self.key)

    def shown(self):
        s = self.st()
        return next((t for t in s["tabs"] if t["id"] == s["shown"]), None) if s else None

    def eval(self, js, timeout=10):
        before = len((self.st() or {}).get("evals", []))
        last = ((self.st() or {}).get("evals") or [{}])[-1].get("n", -1)
        self.cmd("eval", js=js)
        def got():
            ev = (self.st() or {}).get("evals", [])
            new = [e for e in ev if e["n"] > last] if ev else []
            return new[-1]["r"] if new else None
        r = wait(got, timeout)
        return r

    def nav(self, url, title=None, timeout=10):
        # A mark on the old document tells a new load of the same page from the one already shown.
        if title:
            self.eval("window.navMark = 1; return 1")
        self.cmd("nav", url=url)
        if title:
            return wait(lambda: (self.shown() or {}).get("title") == title and not self.shown()["loading"]
                        and self.eval("return window.navMark === undefined") == "true", timeout)
        return True

    def close(self):
        self.write(closed=True)


def opened(home, key, mark):
    """A new copy of space key, once the helper has read its file and opened the space after log offset mark. The
    helper drops the commands already in a copy's file when it first reads it, and state.json is the last run's until
    the space opens."""
    c = Copy(home, key)
    wait(lambda: "copy %s for space %s" % (c.name, key) in home.log()[mark:] and "space %s: opened" % key in home.log()[mark:], 15)
    return c


def panel(c, want, timeout=3):
    return wait(lambda: (c.st() or {}).get("panel") is want, timeout)


def windows(pid):
    out = subprocess.run([WINS, str(pid)], capture_output=True, text=True).stdout
    return [json.loads(l) for l in out.splitlines() if l.strip()]


def server():
    portfile = os.path.join(T, "port")
    p = subprocess.Popen(["/usr/bin/python3", "-I", HERE + "/server.py", portfile])
    port = wait(lambda: open(portfile).read().strip(), 10)
    return p, "http://127.0.0.1:%s" % port


def safari_version():
    out = subprocess.run(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString",
                          "/Applications/Safari.app/Contents/Info.plist"], capture_output=True, text=True).stdout.strip()
    return out or "17.0"


def main():
    srv, base = server()
    try:
        run(base)
    finally:
        srv.terminate()
    print("helper: %d passed, %d failed" % (passed, failed))
    sys.exit(1 if failed else 0)


def run(base):
    A = Home("a")
    # R13: two launches at once leave one helper
    procs = [subprocess.Popen(["/usr/bin/open", "-g", "-j", "--env", "HERDR_BROWSER_TAB_HOME=" + A.h, "--env", "HERDR_BROWSER_TAB_TEST=1",
                               "--env", "HERDR_BROWSER_TAB_IDLE=30", "--env", "HERDR_BROWSER_TAB_WATCH_EVERY=1",
                               "--env", "HERDR_BROWSER_TAB_NATIVE_WAIT=2", APP]) for _ in range(2)]
    for p in procs:
        p.wait()
    pid = wait(A.pid, 15)
    ok(pid is not None, "R13 the helper starts")
    time.sleep(1)
    n = subprocess.run(["/usr/bin/pgrep", "-f", APP + "/Contents/MacOS/HerdrBrowserTab"], capture_output=True, text=True).stdout.split()
    ok(len(n) == 1, "R13 two launches at once leave one helper", n)

    # R15: folders 0700, no listening socket
    modes = {p: stat.S_IMODE(os.lstat(A.state + p).st_mode) for p in ["", "/run", "/run/in", "/spaces"]}
    ok(all(m == 0o700 for m in modes.values()), "R15 state folders are 0700", modes)

    a = Copy(A, "spA")
    ok(wait(lambda: a.shown() and a.shown()["url"] == "about:blank", 15), "R2 a space opens with one blank tab", a.st())
    ok(stat.S_IMODE(os.lstat(A.state + "/spaces/spA").st_mode) == 0o700, "R15 space folder is 0700")
    lsof = subprocess.run(["/usr/sbin/lsof", "-a", "-p", str(pid), "-i"], capture_output=True, text=True).stdout
    ok("LISTEN" not in lsof, "R15 lsof shows no listening socket", lsof)

    # R11
    a.nav(base + "/page", "Fixture page")
    ua = a.eval("return navigator.userAgent")
    ok(ua and ua.endswith("Version/%s Safari/605.1.15" % safari_version()), "R11 user agent looks like Safari", ua)

    # R6: the panel's window bounds equal the computed rect (CG top-left = window + page)
    ok(panel(a, True, 5), "R7 the page shows when every condition holds")
    ws = wait(lambda: [w for w in windows(pid) if w["layer"] == 3 and w["w"] == PAGE["w"]], 5)
    want = dict(x=WINDOW["x"] + PAGE["x"], y=WINDOW["y"] + PAGE["y"], w=PAGE["w"], h=PAGE["h"])
    ok(ws and {k: ws[0][k] for k in "xywh"} == want, "R6 panel bounds equal the computed rect", ws)

    # R6/R7: launched as the mod launches it (open -g -j, hidden), the panel is on screen; and again after a hide
    on = lambda: [w for w in windows(pid) if w["layer"] == 3 and w["w"] == PAGE["w"] and w["on"]]
    ok(wait(on, 3), "R6 the panel is on screen though the helper was launched hidden", windows(pid))
    a.cmd("hideApp")
    time.sleep(0.5)
    ok(wait(on, 3), "R6 the panel is back on screen after the helper is hidden", windows(pid))

    # R7/R14: invalid geometry keeps it hidden
    for bad in [{"x": float("nan"), "y": 0, "w": 5, "h": 5}, {"x": 1e9, "y": 0, "w": 5, "h": 5}, {"x": 0, "y": 0, "w": -5, "h": 5}, {"x": 0, "y": 0, "w": 0, "h": 5}]:
        a.write(page=bad)
        ok(panel(a, False), "R14 page geometry %r keeps the page hidden" % bad)
    a.write(page=PAGE)
    ok(panel(a, True), "R7 valid geometry shows it again")
    for field, val in [("shown", False), ("visible", False), ("stale", True), ("focus", False)]:
        a.write(**{field: val})
        ok(panel(a, False), "R7 hidden when %s is %s" % (field, val))
        a.write(**{field: not val})
        panel(a, True)

    # R4: popups
    a.nav(base + "/page", "Fixture page")
    first = a.shown()["id"]
    a.eval("document.getElementById('blank').click(); return 1")
    ok(wait(lambda: len(a.st()["tabs"]) == 2 and a.shown()["id"] != first and a.shown()["title"] == "Second page", 10), "R4 target=_blank gives a new shown tab", a.st())
    a.cmd("closeTab", id=a.st()["shown"])
    ok(wait(lambda: len(a.st()["tabs"]) == 1, 5), "R4 closeTab")
    a.eval("document.getElementById('open').click(); return 1")
    ok(wait(lambda: len(a.st()["tabs"]) == 2 and a.shown()["id"] != first and a.shown()["title"] == "Second page", 10), "R4 window.open after a click gives a new shown tab")
    op = a.eval("return window.opener !== null && window.opener.location.pathname")
    ok(op == "/page", "R4 window.opener works", op)
    a.eval("window.close(); return 1")
    ok(wait(lambda: len(a.st()["tabs"]) == 1 and a.shown()["id"] == first, 10), "R4 the popup's window.close() closes its tab", a.st())
    a.nav(base + "/autopopup", "Auto popup")
    time.sleep(1.5)
    ok(len(a.st()["tabs"]) == 1, "R4 window.open with no click opens nothing", a.st())
    for _ in range(49):
        a.cmd("newTab")
    ok(wait(lambda: len(a.st()["tabs"]) == 50, 15), "R4 50 page tabs", len(a.st()["tabs"]))
    a.cmd("newTab")
    time.sleep(0.5)
    ok(len(a.st()["tabs"]) == 50 and "50" in a.st()["status"], "R4 the 51st tab is refused", a.st()["status"])
    a.cmd("showTab", id=first)
    wait(lambda: a.st()["shown"] == first, 5)
    a.eval("document.body.innerHTML = '<a id=b target=_blank href=/second>x</a>'; document.getElementById('b').click(); return 1")
    time.sleep(1)
    ok(len(a.st()["tabs"]) == 50 and "new window was not opened" in a.st()["status"], "R4 a 51st popup is refused", a.st()["status"])
    for t in list(a.st()["tabs"]):
        a.cmd("closeTab", id=t["id"])
    ok(wait(lambda: len(a.st()["tabs"]) == 1 and a.shown()["url"] == "about:blank", 15), "R4 closing the last tab leaves about:blank", a.st())

    # R5: address bar refusals and page navigations
    a.nav(base + "/page", "Fixture page")
    for t in ["javascript:alert(1)", "file:///etc/hosts", "data:text/html,x", "https://", "slack://x", " javascript:x", "-https://a"]:
        a.cmd("nav", url=t)
        time.sleep(0.3)
        ok(a.shown()["url"] == base + "/page" and a.st()["status"], "R5 address %r refused, page unchanged" % t, a.st()["status"])
    for t, scheme in [("file:///etc/hosts", "file"), ("mailto:x@example.test", "mailto"), ("slack://open", "slack")]:
        a.eval("location.href = %s; return 1" % json.dumps(t))
        time.sleep(1)
        said = scheme == "file" or a.st()["status"].startswith(scheme + ":")
        ok(said and a.shown()["url"] == base + "/page" and a.eval("return location.pathname") == "/page",
           "R5 a page's main-frame %s: is not opened" % scheme, a.st()["status"])
    a.nav(base + "/fileframe", "File frame")
    time.sleep(1)
    inner = a.eval("const w = document.querySelector('iframe').contentWindow; if (!w) return 'no frame'; try { return w.location.href } catch (e) { return 'cross:' + e.name }")
    ok(inner in ("no frame", "about:blank"), "R5 a file: iframe is refused (no frame, or it stays about:blank)", inner)

    # R8: a bound chord gives one run request; Cmd-L gives focus address; Cmd-C / Cmd-V in a field
    a.write(keys=[{"keys": "cmd-k", "action": "my-tabs.new-tab"}])
    a.nav(base + "/page", "Fixture page")
    a.cmd("focusPage")
    time.sleep(0.5)
    a.cmd("key", chord="cmd-k")
    ok(wait(lambda: [o for o in a.st()["out"] if o.get("run") == "my-tabs.new-tab"], 5), "R8 a bound chord is taken: a run request", a.st()["out"])
    time.sleep(0.5)
    ok(len([o for o in a.st()["out"] if o.get("run")]) == 1, "R8 exactly one run request", a.st()["out"])
    a.cmd("focusPage")
    time.sleep(0.5)
    a.cmd("key", chord="cmd-l")
    ok(wait(lambda: [o for o in a.st()["out"] if o.get("focus") == "address"], 5), "R8 Cmd-L asks the mod to focus the address field")
    a.eval("const f = document.getElementById('f'); f.value = 'x'; f.focus(); f.select(); return 1")
    for ch, sel in [("cmd-c", "copy:"), ("cmd-v", "paste:"), ("cmd-a", "selectAll:")]:
        a.cmd("key", chord=ch)
        ok(wait(lambda: "edit:" + sel in A.testlog(), 3), "R8 %s goes to the page as %s" % (ch, sel))
    ok(not [o for o in a.st()["out"] if o.get("run") and o["n"] > 1], "R8 edit keys are not handed to Herdr", a.st()["out"])

    # R9: dialogs, file chooser, download, refused permissions
    r = a.eval("alert('x'); return confirm('y') + ':' + prompt('z')")
    ok(r == "true:answer" and all("sheet:" + k in A.testlog() for k in ["alert", "confirm", "prompt"]),
       "R9 alert, confirm and prompt are answered in a sheet on the panel", (r, A.testlog()))
    # A dialog while its page is hidden waits for the page, then shows as a sheet; the helper keeps working meanwhile.
    a.write(shown=False)
    ok(panel(a, False), "R9 the page is hidden")
    a.eval("setTimeout(() => { window.answer = confirm('held') }, 0); return 1")
    time.sleep(1.5)
    ok("held:confirm" in A.testlog() and A.testlog().count("sheet:confirm") == 1,
       "R9 a dialog from a hidden page waits: no window comes up", A.testlog())
    busy = Copy(A, "spBusy")
    ok(wait(lambda: busy.shown(), 15), "R9 the helper keeps working while a dialog waits", busy.st())
    busy.close()
    a.write(shown=True)
    ok(wait(lambda: A.testlog().count("sheet:confirm") == 2, 5), "R9 the waiting dialog shows as a sheet once its page is shown", A.testlog())
    ok(a.eval("return String(window.answer)") == "true", "R9 the waiting dialog's answer reaches the page")
    a.eval("document.getElementById('file').click(); return 1")
    ok(wait(lambda: "open-panel:cancel" in A.testlog(), 5), "R9 a file chooser, cancelled")
    open(A.h + "/pick", "w").write("picked\n")
    a.eval("window.got = new Promise(r => document.getElementById('file').onchange = () => r(document.getElementById('file').files[0].name)); document.getElementById('file').click(); return 1")
    name = a.eval("return await window.got")
    ok(name == "pick" and "open-panel:pick" in A.testlog(), "R9 a file chooser, picked", name)
    a.nav(base + "/download")
    ok(wait(lambda: "save-panel" in A.testlog() and os.listdir(A.h + "/downloads"), 10), "R9 a download asks where to save it")
    ok(wait(lambda: all(not n.startswith(".") and "evil" not in n for n in os.listdir(A.h + "/downloads")), 2),
       "R9 no path from the page's file name", os.listdir(A.h + "/downloads") if os.path.isdir(A.h + "/downloads") else "")
    a.nav(base + "/page", "Fixture page")
    cam = a.eval("try { await navigator.mediaDevices.getUserMedia({video: true}); return 'granted' } catch (e) { return e.name }")
    ok(cam not in (None, "granted"), "R9 camera is refused", cam)
    geo = a.eval("return await new Promise(r => navigator.geolocation.getCurrentPosition(() => r('granted'), e => r('denied ' + e.code)))", 15)
    ok(geo and geo.startswith("denied"), "R9 geolocation is refused", geo)
    a.cmd("nav", url=base + "/basic")
    ok(wait(lambda: "Open in Chrome" in a.st()["status"], 10), "R9 Basic auth is refused", a.st()["status"])

    # R2 + R10 sign-in hook: cookies set before the first load, hostile entries skipped, a watched file re-runs it
    watchf = A.h + "/watched"
    open(watchf, "w").write("1")
    cookies = [
        {"name": 7, "value": "FIXVAL1", "domain": "127.0.0.1"}, {"name": "", "value": "FIXVAL2", "domain": "127.0.0.1"},
        {"name": "a=b", "value": "FIXVAL3", "domain": "127.0.0.1"}, {"name": "a;b", "value": "FIXVAL4", "domain": "127.0.0.1"},
        {"name": "a b", "value": "FIXVAL5", "domain": "127.0.0.1"}, {"name": "a\nb", "value": "FIXVAL6", "domain": "127.0.0.1"},
        {"name": "v1", "value": "FIX;VAL7", "domain": "127.0.0.1"}, {"name": "v2", "value": "FIX\rVAL8", "domain": "127.0.0.1"},
        {"name": "d", "value": "FIXVAL9", "domain": ""}, {"name": "e1", "value": "FIXVALA", "domain": "127.0.0.1", "expires": "soon"},
        {"name": "good1", "value": "FIXVALGOOD", "domain": "127.0.0.1"},
        {"name": "good2", "value": "FIXVALGOOD", "domain": "127.0.0.1", "expires": time.time() + 86400},
    ]
    body = json.dumps({"cookies": cookies, "watch": ["rel/path", "", 7, watchf]})
    body = body.replace('"soon"}', '"soon"}, {"name": "e2", "value": "FIXVALB", "domain": "127.0.0.1", "expires": 1e309}')
    A.hook_out(raw=body)
    h1 = Copy(A, "spHook1")
    h2 = Copy(A, "spHook2")
    for c in (h1, h2):
        wait(lambda: c.shown(), 15)
        c.nav(base + "/page", "Fixture page")
    got = h1.eval("return document.cookie")
    ok(got and sorted(x.split("=")[0].strip() for x in got.split(";")) == ["good1", "good2"], "R10 hostile cookies skipped, valid ones set", got)
    many = [{"name": "m%d" % i, "value": "FIXVALM", "domain": "127.0.0.1"} for i in range(501)]
    A.hook_out({"cookies": many})
    h3 = Copy(A, "spHook3")
    wait(lambda: h3.shown(), 15)
    h3.nav(base + "/page", "Fixture page")
    cnt = h3.eval("return document.cookie.split(';').filter(x => x.trim().startsWith('m')).length")
    ok(cnt == "500", "R10 501 cookies: 500 used", cnt)
    A.hook_out({"cookies": [{"name": "fresh", "value": "FIXVALNEW", "domain": "127.0.0.1"}], "watch": [watchf]})
    time.sleep(1.1)
    open(watchf, "w").write("22")
    for c, label in [(h1, "spHook1"), (h2, "spHook2")]:
        v = wait(lambda: "fresh=" in (c.eval("return document.cookie") or ""), 8)
        ok(v, "R10 a rewritten watched file sets the new cookie in open space %s" % label)
    ok("good1=" in (h1.eval("return document.cookie") or ""), "R10 cookies already in the store stay")
    arg = open(A.h + "/hookargs").read().splitlines()
    ok(A.state + "/spaces/spHook1" in arg, "R10 the hook gets the space folder, absolute", arg[:3])

    # R10 hook failures: each fresh space shows "Sign-in hook failed"; missing gives no message
    for i, (label, setup) in enumerate([
        ("bad JSON", lambda: A.hook_out(raw="{not json")), ("a non-object", lambda: A.hook_out(raw="[1, 2]")),
        ("exit 1", lambda: A.hook_out({"cookies": []}, code=1)),
        ("over 1 MiB", lambda: open(A.h + "/hookbig", "w").close()),
        ("not executable", lambda: os.chmod(A.h + "/sign-in", 0o644))]):
        setup()
        c = Copy(A, "spFail%d" % i)
        ok(wait(lambda: c.st() and "Sign-in hook failed" in c.st()["status"] and c.shown(), 15), "R10 a hook with %s: Sign-in hook failed, plain browser" % label, c.st())
        for f in ["hookbig"]:
            if os.path.exists(A.h + "/" + f):
                os.unlink(A.h + "/" + f)
        os.chmod(A.h + "/sign-in", 0o755)
        A.hook_out({"cookies": []})
    open(A.h + "/hookhang", "w").close()
    t0 = time.time()
    c = Copy(A, "spHang")
    done = wait(lambda: c.st() and "Sign-in hook failed" in c.st()["status"], 20)
    took = time.time() - t0
    ok(done and 9 <= took <= 14, "R10 a 20 s hang is killed at 10 s (%.1f s)" % took)
    time.sleep(0.5)
    left = subprocess.run(["/usr/bin/pgrep", "-f", "sleep 20.0271"], capture_output=True, text=True).stdout.split()
    ok(not left, "R10 the hung hook's child is killed with it", left)
    os.unlink(A.h + "/hookhang")
    os.rename(A.h + "/sign-in", A.h + "/sign-in.off")
    c = Copy(A, "spNoHook")
    ok(wait(lambda: c.shown(), 15) and c.st()["status"] == "", "R10 a missing hook: no message", c.st())
    os.rename(A.h + "/sign-in.off", A.h + "/sign-in")
    err = open(A.h + "/stderr.log").read() if os.path.exists(A.h + "/stderr.log") else ""
    seen = A.log() + err + "".join(json.dumps([(A.st(k) or {}).get("status"), (A.st(k) or {}).get("tabs")]) for k in os.listdir(A.state + "/spaces"))
    ok("FIXVAL" not in seen and "good1" not in seen, "R10 no cookie name or value in the log, status or stderr")

    # R14: hostile input files are ignored
    d = A.state + "/run/in"
    valid = json.dumps(dict(v=1, key="spX", shown=True, visible=True, focus=True, window=WINDOW, page=PAGE, keys=[], cmds=[]))
    for nm in [".x.json", "ABCDEFGHIJKLMNOP.json", "abc.json", "abcdefghij0123456.json"]:
        open(os.path.join(d, nm), "w").write(valid.replace("spX", "spBadName" + str(len(nm))))
    os.makedirs(T + "/elsewhere", exist_ok=True)
    open(T + "/elsewhere/x.json", "w").write(valid.replace("spX", "spSymlink"))
    os.symlink(T + "/elsewhere/x.json", d + "/symlinkxxxxxxxxx.json")
    os.mkfifo(d + "/fifoxxxxxxxxxxxx.json")
    open(d + "/bigxxxxxxxxxxxxx.json", "w").write(valid.replace("spX", "spBig")[:-1] + ', "pad": "' + "x" * (300 * 1024) + '"}')
    open(d + "/badkeyxxxxxxxxxx.json", "w").write(valid.replace("spX", "../x"))
    time.sleep(2.5)
    sp = os.listdir(A.state + "/spaces")
    ok(not [s for s in sp if s.startswith(("spBadName", "spSymlink", "spBig"))] and ".." not in sp and "x" not in sp,
       "R14 bad names, a symlink, a FIFO, a 300 KiB file and a bad key are ignored", sp)
    ok(A.pid() == pid, "R14 the FIFO did not hang the helper")
    # R3: refused keys write nothing
    for k in ["", ".", "..", "a/../b", "/abs", "-x", "--help", "a b", "@x", "x@", "a@b@c", "sp1;rm", "a" * 65]:
        Copy(A, k)
    time.sleep(2)
    ok(sorted(os.listdir(A.state + "/spaces")) == sorted(sp), "R3 hostile keys write nothing", os.listdir(A.state + "/spaces"))
    # R15: a space folder that is a symlink is refused
    os.makedirs(T + "/elsewhere-space")
    os.symlink(T + "/elsewhere-space", A.state + "/spaces/spLinked")
    Copy(A, "spLinked")
    time.sleep(2)
    ok(not os.listdir(T + "/elsewhere-space") and "space spLinked: folder refused" in A.log(),
       "R15 a symlinked space folder is refused", os.listdir(T + "/elsewhere-space"))
    # R14: an input file older than the idle limit is deleted; a fresh one stays
    oldf = d + "/oldxxxxxxxxxxxxx.json"
    open(oldf, "w").write(valid.replace("spX", "spOld"))
    os.utime(oldf, (time.time() - 120, time.time() - 120))
    a.write()
    ok(wait(lambda: not os.path.exists(oldf), 5), "R14 an input file older than the idle limit is deleted")
    ok(os.path.exists(d + "/" + a.name + ".json"), "R14 a fresh input file stays")
    # R14: commands sent while a space is starting are applied once it is ready
    open(A.h + "/hookslow", "w").close()
    sl = Copy(A, "spSlow")
    ok(wait(lambda: (sl.st() or {}).get("status") == "Starting…", 10), "R14 a space with a slow hook is starting", sl.st())
    sl.cmd("newTab")
    sl.cmd("nav", url=base + "/second")
    os.unlink(A.h + "/hookslow")
    ok(wait(lambda: len(sl.st()["tabs"]) == 2 and (sl.shown() or {}).get("title") == "Second page", 15),
       "R14 commands sent while a space starts are applied once it is ready", sl.st())
    # commands present on first sight are not replayed
    fs = Copy(A, "spReplay")
    wait(lambda: fs.shown(), 15)
    time.sleep(0.5)
    n0 = len(fs.st()["tabs"])
    late = Copy(A, "spReplay")
    late.cmds = [dict(n=1, t="newTab"), dict(n=2, t="newTab")]
    late.n = 2
    late.write()
    time.sleep(1.5)
    ok(len(fs.st()["tabs"]) == n0, "R14 commands present on first sight are not replayed", fs.st()["tabs"])
    late.cmd("newTab")
    ok(wait(lambda: len(fs.st()["tabs"]) == n0 + 1, 5), "R14 a later command is applied")

    posted = saved_pages(A, base)
    agents(A, base, a)
    hosts_running, ext_hook = extensions(A, base)

    # cookies and tabs survive a helper restart; every space shares one store; session cookies are kept
    a.nav(base + "/setcookie?name=onlyA", "Cookie set")
    a.nav(base + "/setsession", "Session set")
    a.nav(base + "/page", "Fixture page")
    a.cmd("newTab")
    wait(lambda: len(a.st()["tabs"]) == 2, 5)
    a.nav(base + "/second", "Second page")
    b = Copy(A, "spB")
    wait(lambda: b.shown(), 15)
    b.nav(base + "/page", "Fixture page")
    ok("onlyA=1" in (b.eval("return document.cookie") or ""), "shared store: space B sees space A's cookie")
    tabs_before = [t["url"] for t in a.st()["tabs"]]
    time.sleep(1.5)
    t0 = time.time()
    A.stop()
    ok(A.pid() is None and time.time() - t0 < 5, "R2 the helper stopped (%.1f s)" % (time.time() - t0))
    ok(wait(lambda: hosts_running() == 0, 5), "R20 the helper's quit kills a host still connected", hosts_running())
    sess = A.state + "/session-cookies"
    kept = names_in(sess)
    ok(os.path.exists(sess) and stat.S_IMODE(os.lstat(sess).st_mode) == 0o600, "session cookies: the file is 0600 after a SIGTERM quit")
    ok({"SESSNAME", "SESSHTTP"} <= kept and "onlyA" not in kept, "session cookies: session ones kept, not one with an expiry", sorted(kept)[:10])
    mark = len(A.log())
    A.launch(idle=4)
    pid = wait(A.pid, 15)
    a = opened(A, "spA", mark)
    b = opened(A, "spB", mark)
    ok(wait(lambda: a.st() and [t["url"] for t in a.st()["tabs"]] == tabs_before, 15), "R2 page tabs come back after a restart", (tabs_before, a.st()))
    ok(wait(lambda: not os.path.lexists(sess), 5), "session cookies: the file is gone after the restore")
    a.cmd("showTab", id=a.st()["tabs"][0]["id"])
    time.sleep(0.5)
    a.nav(base + "/page", "Fixture page")
    ok([t["url"] for t in a.st()["tabs"]] == [base + "/page", base + "/second"], "R2 commands sent right after a restart are applied", a.st())
    got = a.eval("return document.cookie") or ""
    ok("onlyA=1" in got, "R2 a cookie set in space A is there after a restart")
    ok("SESSNAME=SESSVAL1" in got, "session cookies: a session cookie is there after a SIGTERM restart", got[-200:])
    wait(lambda: b.shown(), 15)
    b.nav(base + "/page", "Fixture page")
    got = b.eval("return document.cookie") or ""
    ok("onlyA=1" in got and "SESSNAME=SESSVAL1" in got, "shared store: and in space B after a restart")
    p = Copy(A, "spPost")
    ok(wait(lambda: p.st() and [t["url"] for t in p.st()["tabs"]] == posted, 15),
       "saved pages: a tab left on a POST result reopens at the page before it", (posted, p.st()))
    p.close()

    # R13: idle quit (short test value) after the last heartbeat
    a.close(); b.close()
    t0 = time.time()
    gone = wait(lambda: A.pid() is None, 15)
    ok(gone and time.time() - t0 < 10, "R13 the helper quits after the last heartbeat (idle %.1f s)" % (time.time() - t0))

    # R20.6: closing a space kills its hosts; R20.4: a first hook run that fails, then a good one
    ok("SESSNAME" in names_in(sess), "session cookies: kept at an idle quit")
    mark = len(A.log())
    A.launch(idle=4)
    wait(A.pid, 15)
    a = opened(A, "spA", mark)
    A.hook_out(ext_hook)
    e3 = opened(A, "spExt3", mark)
    ok(wait(lambda: (a.write(), e3.write(), e3.shown())[2], 20), "R20 a space with an extension opens after a restart")
    e3.nav(base + "/page", "Fixture page")
    ok("SESSNAME=SESSVAL1" in (e3.eval("return document.cookie") or ""), "session cookies: there after an idle quit and a restart with none new")
    wait(lambda: e3.eval("return document.documentElement.dataset.extRuns || ''") == "1", 5)
    ext(e3, "hold", host="fixture_host", n=1, msg={"mode": "silent"})
    ok(wait(lambda: (a.write(), hosts_running() == 1)[1], 5), "R20.6 a host held by a space runs", hosts_running())
    e3.close()
    ok(wait(lambda: (a.write(), "space spExt3: closed" in A.log() and hosts_running() == 0)[1], 15) and A.pid(),
       "R20.6 closing a space kills its hosts, the helper runs on", (hosts_running(), A.log()[-300:]))
    A.hook_out(raw="", code=1)
    e4 = Copy(A, "spExt4")
    ok(wait(lambda: (a.write(), e4.write(), "Sign-in hook failed" in ((e4.st() or {}).get("status") or ""))[2], 20),
       "R20.4 a space whose first hook run fails opens", e4.st())
    A.hook_out(ext_hook)
    open(ext_hook["watch"][0], "a").write("2")
    ok(wait(lambda: (a.write(), e4.write(), "space spExt4: extension 1 loaded" in A.log())[2], 15),
       "R20.4 the space's first good hook run loads its extensions", A.log()[-400:])
    e4.cmd("newTab")
    wait(lambda: (e4.st() or {}).get("tabs") and len(e4.st()["tabs"]) == 2, 5)
    e4.nav(base + "/page", "Fixture page")
    runs = wait(lambda: e4.eval("return document.documentElement.dataset.extRuns || ''") or None, 5)
    ok(runs == "1", "R20.4 its content script runs in a page opened after", runs)
    e4.close()
    a.close()
    ok(wait(lambda: A.pid() is None, 15), "R13 the helper quits after its last spaces close")

    # R13: Herdr's termination notice
    fake_id = os.environ["FAKE_ID"]
    mark = len(A.log())
    A.launch(idle=60, extra=["HERDR_BROWSER_TAB_HERDR_ID=" + fake_id])
    pid = wait(A.pid, 15)
    a = opened(A, "spA", mark)
    subprocess.run(["/usr/bin/open", "-g", "-j", FAKE])
    fpid = wait(lambda: subprocess.run(["/usr/bin/pgrep", "-f", FAKE + "/Contents/MacOS/"], capture_output=True, text=True).stdout.split(), 10)
    ok(fpid, "fake Herdr started")
    time.sleep(2.5)  # the helper looks for Herdr once a second; it watches only an app it has seen
    if fpid:
        os.kill(int(fpid[0]), signal.SIGTERM)
    ok(wait(lambda: A.pid() is None, 10), "R13 the helper quits when Herdr quits")
    ok("SESSNAME" in names_in(sess), "session cookies: kept when Herdr quits")

    # R20.6: the app's own terminate (its Quit item, an AppleEvent quit) ends the hosts, through quit() once
    mark = len(A.log())
    A.launch(idle=60)
    wait(A.pid, 15)
    A.hook_out(ext_hook)
    e5 = opened(A, "spExt5", mark)
    ok(wait(lambda: e5.shown(), 20), "R20 a space with an extension opens again")
    e5.nav(base + "/page", "Fixture page")
    ok("SESSNAME=SESSVAL1" in (e5.eval("return document.cookie") or ""), "session cookies: there after Herdr quit and a restart")
    wait(lambda: e5.eval("return document.documentElement.dataset.extRuns || ''") == "1", 5)
    ext(e5, "hold", host="fixture_host", n=1, msg={"mode": "silent"})
    ok(wait(lambda: hosts_running() == 1, 5), "R20.6 a held host runs before terminate", hosts_running())
    quits = A.log().count(" quit\n")
    e5.cmd("terminate")
    ok(wait(lambda: A.pid() is None, 10), "R20.6 terminate ends the helper")
    ok(wait(lambda: hosts_running() == 0, 5), "R20.6 terminate kills a host still connected", hosts_running())
    ok(A.log().count(" quit\n") == quits + 1, "R20.6 terminate runs quit once", A.log()[-300:])
    ok("SESSNAME" in names_in(sess), "session cookies: kept at the Quit item (terminate)")

    # session cookies: after terminate they come back; one the site deletes stays deleted
    A.hook_out({"cookies": []})
    mark = len(A.log())
    A.launch(idle=60)
    wait(A.pid, 15)
    a = opened(A, "spA", mark)
    wait(lambda: a.shown(), 15)
    a.nav(base + "/page", "Fixture page")
    ok("SESSNAME=SESSVAL1" in (a.eval("return document.cookie") or ""), "session cookies: there after terminate and a restart")
    ok(not [t for t in a.st()["tabs"] if "/setsession" in t["url"]], "session cookies: no saved page sets the cookie again", a.st()["tabs"])
    a.nav(base + "/delsession", "Session deleted")
    A.stop()
    kept = names_in(sess)
    ok("SESSNAME" not in kept and "SESSHTTP" in kept, "session cookies: one the site deleted is not kept", sorted(kept)[:10])
    mark = len(A.log())
    A.launch(idle=60)
    wait(A.pid, 15)
    a = opened(A, "spA", mark)
    wait(lambda: a.shown(), 15)
    a.nav(base + "/page", "Fixture page")
    ok("SESSNAME" not in (a.eval("return document.cookie") or ""), "session cookies: and it is gone after a restart")
    A.stop()
    lg = A.log()
    ok(re.search(r"kept \d+ session cookies \(\d+ sites\)", lg) and re.search(r"restored \d+ session cookies", lg) and "shared store: new" in lg,
       "session cookies: the log has the counts", lg[-400:])
    ok("SESSVAL" not in lg and "SESSNAME" not in lg and "SESSHTTP" not in lg, "session cookies: no name or value in the log")

    hostile_session_files(base)
    store_choice()
    hung_store(base)

    # R15: a state folder that is a symlink is refused
    S = Home("s")
    os.makedirs(T + "/real-state")
    os.symlink(T + "/real-state", S.state)
    S.launch()
    time.sleep(3)
    ok(not os.listdir(T + "/real-state"), "R15 a symlinked state folder is refused", os.listdir(T + "/real-state"))


def names_in(path):
    """The cookie names in a session-cookies file (a test fixture's own cookies); empty when there is none."""
    try:
        return {c.get("name") for c in json.load(open(path))}
    except (OSError, ValueError):
        return set()


def saved(home, key):
    try:
        return [t["url"] for t in json.load(open("%s/spaces/%s/tabs.json" % (home.state, key)))["tabs"]]
    except (OSError, ValueError, KeyError):
        return None


def saved_pages(A, base):
    """tabs.json keeps the last page not reached by a form POST. Returns the saved list the space ends with."""
    p = Copy(A, "spPost")
    ok(wait(lambda: p.shown(), 15), "saved pages: a space opens", p.st())
    is_saved = lambda want: wait(lambda: saved(A, "spPost") == want, 5)
    submit = lambda form: p.eval("document.getElementById(%s).submit(); return 1" % json.dumps(form))
    p.nav(base + "/app", "App page")
    ok(is_saved([base + "/app"]), "saved pages: a GET page is saved", saved(A, "spPost"))
    submit("login")
    ok(wait(lambda: (p.shown() or {}).get("title") == "Home page", 10) and is_saved([base + "/home"]),
       "saved pages: a POST that redirects with a GET saves the page it lands on", saved(A, "spPost"))
    p.nav(base + "/app", "App page")
    submit("stop")
    ok(wait(lambda: (p.shown() or {}).get("title") == "Stay signed in", 10) and p.shown()["url"] == base + "/stop",
       "saved pages: the POST result shows", p.shown())
    time.sleep(0.5)
    ok(is_saved([base + "/app"]), "saved pages: a POST result is never saved; the page before it is", saved(A, "spPost"))
    p.eval("location.href = '/home'; return 1")
    ok(wait(lambda: (p.shown() or {}).get("title") == "Home page", 10) and is_saved([base + "/home"]),
       "saved pages: a POST result that goes on with a GET saves the GET page", saved(A, "spPost"))
    p.nav(base + "/app", "App page")
    submit("blankpost")
    time.sleep(1)
    ok(is_saved([base + "/app"]), "saved pages: a form POST to about:blank saves the page before it", (p.shown(), saved(A, "spPost")))
    p.nav(base + "/app", "App page")
    submit("datapost")
    time.sleep(1)
    ok(p.shown()["url"] == base + "/app" and is_saved([base + "/app"]), "saved pages: a form POST to a data: URL is refused, page kept",
       (p.shown(), saved(A, "spPost")))
    p.eval("history.pushState({}, '', '/app/pushed'); return 1")
    ok(is_saved([base + "/app/pushed"]), "saved pages: a pushState on a GET page saves the pushed URL", saved(A, "spPost"))
    p.eval("history.replaceState({}, '', '/app/replaced'); return 1")
    ok(is_saved([base + "/app/replaced"]), "saved pages: a replaceState on a GET page saves the new URL", saved(A, "spPost"))
    p.nav(base + "/app", "App page")
    submit("stop")
    wait(lambda: (p.shown() or {}).get("title") == "Stay signed in", 10)
    p.cmd("newTab")
    wait(lambda: len(p.st()["tabs"]) == 2, 5)
    p.eval("const f = document.createElement('form'); f.method = 'post'; f.action = %s; document.body.appendChild(f); f.submit(); return 1"
           % json.dumps(base + "/stop"))
    ok(wait(lambda: (p.shown() or {}).get("title") == "Stay signed in", 10) and is_saved([base + "/app", "about:blank"]),
       "saved pages: a tab whose first navigation is a POST saves about:blank", saved(A, "spPost"))
    p.close()
    return saved(A, "spPost")


def hostile_session_files(base):
    """A session-cookies file that is not a 0600 regular file of at most 1 MiB holding a JSON array is deleted, unused."""
    H = Home("h")
    os.makedirs(H.state, mode=0o700)
    sess = H.state + "/session-cookies"
    good = json.dumps([{"name": "HOSTOK", "value": "1", "domain": "127.0.0.1", "path": "/"}])
    target = T + "/hostile-target"

    def plant_link():
        open(target, "w").write(good.replace("HOSTOK", "HOSTLINK"))
        os.chmod(target, 0o600)
        os.symlink(target, sess)

    def plant(body, mode=0o600):
        def f():
            open(sess, "w").write(body)
            os.chmod(sess, mode)
        return f

    cases = [("a symlink", plant_link, "HOSTLINK"), ("mode 0644", plant(good.replace("HOSTOK", "HOST644"), 0o644), "HOST644"),
             ("over 1 MiB", plant(good.replace("HOSTOK", "HOSTBIG")[:-1] + ", \"" + "x" * (1 << 20) + "\"]"), "HOSTBIG"),
             ("not JSON", plant("{not json"), "HOSTNJ"), ("a JSON object", plant('{"name": "HOSTOBJ"}'), "HOSTOBJ"),
             ("valid", plant(good), "HOSTOK")]
    for label, setup, name in cases:
        setup()
        H.launch()
        wait(H.pid, 15)
        c = Copy(H, "spHostile")
        opened = wait(lambda: c.shown(), 15)
        c.nav(base + "/page", "Fixture page")
        got = c.eval("return document.cookie") or ""
        gone = not os.path.lexists(sess)
        if label == "valid":
            ok(opened and gone and name + "=1" in got, "hostile session files: a valid one is restored and deleted", got)
        else:
            ok(opened and gone and name not in got, "hostile session files: %s is deleted, not used, the space opens" % label, (opened, gone, got))
        H.stop()
        if os.path.lexists(sess):
            os.unlink(sess)
    ok(os.path.exists(target), "hostile session files: a symlink's target is left alone")
    ok(H.log().count("session cookies file refused") == 5, "hostile session files: each refusal is logged", H.log()[-600:])


def store_uuid(key, salt):
    b = bytearray(hashlib.sha256(("herdr-browser-tab:" + salt + key).encode()).digest()[:16])
    b[6] = (b[6] & 0x0F) | 0x80
    b[8] = (b[8] & 0x3F) | 0x80
    return str(uuid.UUID(bytes=bytes(b)))


def folder_bytes(root):
    n = 0
    for d, _, fs in os.walk(root):
        for f in fs:
            st = os.lstat(os.path.join(d, f))
            if stat.S_ISREG(st.st_mode):
                n += st.st_size
    return n


def store_choice():
    """The shared store is the store folder with the most bytes, kept in <state>/store; old folders stay."""
    M = Home("m")
    for k in ("spOld1", "spOld2"):
        os.makedirs(M.state + "/spaces/" + k, mode=0o700)
    bundle = os.environ["FAKE_ID"][:-len(".test-herdr")]
    stores = os.path.join(os.environ["HOME"], "Library/WebKit", bundle, "WebsiteDataStore")
    os.makedirs(stores, exist_ok=True)
    # The earlier homes' stores sit in the same folder, so u2 is made larger than any of them.
    most = max([folder_bytes(stores + "/" + n) for n in os.listdir(stores)] + [0])
    u1, u2 = store_uuid("spOld1", M.h), store_uuid("spOld2", M.h)
    for u, n in [(u1, 100), (u2, most + 20000)]:
        os.makedirs(stores + "/" + u + "/fixture", exist_ok=True)
        open(stores + "/" + u + "/fixture/pad", "wb").write(b"x" * n)

    def start():
        # shown() can be true from the last run's state.json, so this waits for this run's line in the log.
        n = M.log().count("space spNew: opened")
        M.launch()
        wait(M.pid, 15)
        Copy(M, "spNew")
        return wait(lambda: M.log().count("space spNew: opened") > n, 15)

    ok(start(), "store choice: a space opens")
    sf = M.state + "/store"
    got = open(sf).read().strip().lower() if os.path.exists(sf) else ""
    ok(got == u2 and stat.S_IMODE(os.lstat(sf).st_mode) == 0o600, "store choice: the store with the most bytes, kept in <state>/store (0600)", (got, u1, u2))
    ok("shared store: the one with the most data" in M.log(), "store choice: logged", M.log()[-300:])
    ok(all(os.path.isdir(stores + "/" + u + "/fixture") for u in (u1, u2)), "store choice: no old store folder is removed")
    M.stop()

    # remove.sh without --data deletes <state> and keeps the WebKit folders: the same store comes back.
    shutil.rmtree(M.state)
    start()
    got = open(sf).read().strip().lower() if os.path.exists(sf) else ""
    ok(got == u2, "store choice: after the state folder is deleted, the same store is chosen again", (got, u2))
    M.stop()

    # A store file that is not 0600 is not used; the choice is made again and the file rewritten.
    open(sf, "w").write(u1 + "\n")
    os.chmod(sf, 0o644)
    start()
    got = open(sf).read().strip().lower()
    ok(got == u2 and stat.S_IMODE(os.lstat(sf).st_mode) == 0o600, "store choice: a store file with mode 0644 is refused and rewritten",
       (got, oct(os.lstat(sf).st_mode)))
    M.stop()

    open(stores + "/" + u1 + "/fixture/pad", "wb").write(b"x" * (most + 90000))
    start()
    ok(open(sf).read().strip().lower() == u2, "store choice: a later start keeps the id in the file")
    M.stop()


def net_pids():
    """The test app's own WebKit networking processes, found by the files they hold under the test bundle id."""
    bundle = os.environ["FAKE_ID"][:-len(".test-herdr")]
    out = subprocess.run(["/usr/sbin/lsof", "-n", "-c", "com.apple.WebKit", "-Fpcn"], capture_output=True, text=True).stdout
    pids, pid, cmd = set(), None, ""
    for line in out.splitlines():
        if line.startswith("p"):
            pid = int(line[1:])
        elif line.startswith("c"):
            cmd = line[1:]
        elif line.startswith("n") and bundle in line and "Networking" in cmd:
            pids.add(pid)
    return pids


def hung_store(base):
    """R3.2: with the cookie store hung (its networking process stopped), a quit still ends in about 2 s."""
    G = Home("g")
    G.launch(idle=60)
    wait(G.pid, 15)
    g = Copy(G, "spHung")
    ok(wait(lambda: g.shown(), 15), "hung store: a space opens")
    g.nav(base + "/setsession", "Session set")
    pids = wait(lambda: len(net_pids()) == 1 and net_pids(), 10) or set()
    ok(len(pids) == 1, "hung store: the test app's own networking process is found", pids)
    if len(pids) != 1:
        G.stop()
        return
    for p in pids:
        os.kill(p, signal.SIGSTOP)
    try:
        t0 = time.time()
        os.kill(G.pid(), signal.SIGTERM)
        gone = wait(lambda: G.pid() is None, 10)
        dt = time.time() - t0
        ok(gone and dt < 4, "hung store: the helper quits within about 2 s (%.1f s)" % dt)
        ok("cookie store did not answer in 2 s" in G.log(), "hung store: the log says so", G.log()[-300:])
        ok(not os.path.lexists(G.state + "/session-cookies"), "hung store: no session-cookies file written")
    finally:
        for p in pids:
            try:
                os.kill(p, signal.SIGCONT)
            except ProcessLookupError:
                pass


def agents(A, base, a):
    """The browser-tab command against this helper, with a fake herdr-app listing spaces spAgA (terminal tAgA) and
    spAgB (terminal tAgB)."""
    abin = T + "/agentbin"
    os.makedirs(abin)
    ls = {"spaces": [{"id": k, "machine": None, "tabs": [{"id": "tb" + k, "terminals": [{"terminal": t, "sub_agents": []}]}]}
                     for k, t in [("spAgA", "tAgA"), ("spAgB", "tAgB"), ("spAgGone", "tAgGone")]]}
    open(abin + "/ls.json", "w").write(json.dumps(ls))
    open(abin + "/herdr-app", "w").write("#!/bin/sh\n[ \"$1\" = ls ] && cat '%s/ls.json'\n" % abin)
    os.chmod(abin + "/herdr-app", 0o755)
    shutil.copy(CLI, abin + "/browser-tab")
    ca, cb = Copy(A, "spAgA"), Copy(A, "spAgB", shown=False)
    a.write(shown=False)
    beat = [a, ca, cb]
    ok(wait(lambda: ca.shown() and cb.shown(), 15), "agents: two spaces open", (ca.st(), cb.st()))

    def bt(tid, *args, env=None):
        for c in beat:
            c.write()
        e = {"HOME": os.environ["HOME"], "PATH": abin + ":/usr/bin:/bin", "HERDR_BROWSER_TAB_HOME": A.h, "HC_TERMINAL_ID": tid}
        e.update(env or {})
        r = subprocess.run([CLI] + list(args), capture_output=True, text=True, env=e, timeout=90, cwd=T)
        try:
            out = json.loads(r.stdout)
        except ValueError:
            out = None
        return r.returncode, out or {}, r.stdout + r.stderr

    adir, bdir = A.state + "/spaces/spAgA", A.state + "/spaces/spAgB"
    b_url = cb.shown()["url"]
    b_dirs = lambda: [os.stat(bdir + d).st_mtime_ns for d in ("/ask", "/answer") if os.path.isdir(bdir + d)]
    b_before = b_dirs()
    first = ca.shown()["id"]

    # open and read back
    code, o, raw = bt("tAgA", "open", base + "/form")
    ok(code == 0 and o.get("ok") and o.get("url") == base + "/form" and o.get("title") == "Form page" and o.get("tab") != first
       and o.get("loading") is False, "open: a new page tab with the fixture's url and title", raw)
    tab = o.get("tab")
    ok(ca.st()["shown"] == tab, "open: the new tab is shown", ca.st())
    code, o, raw = bt("tAgA", "read")
    names = [c.get("name") for c in o.get("controls", [])]
    ok(code == 0 and o.get("url") == base + "/form" and o.get("title") == "Form page" and o.get("tab") == tab
       and "FIXTEXT" in o.get("text", "") and o.get("truncated") is False, "read: the same url, title and the page text", raw)
    ok(all(n in names for n in ["Name", "Password", "Go", "Next page", "File link", "Notes"]) and all(
        set(c) <= {"ref", "tag", "type", "role", "name"} for c in o["controls"]), "read: the controls and their names", o.get("controls"))
    ok([t["id"] for t in o.get("tabs", []) if t.get("shown")] == [tab], "read: the page tabs, this one shown", o.get("tabs"))

    # type, click, refs, counts
    code, o, raw = bt("tAgA", "type", "#name", "hello")
    ok(code == 0 and o.get("ok") and ca.eval("return document.getElementById('name').value") == "hello", "type: the input's value is hello", raw)
    code, o, raw = bt("tAgA", "type", "#pw", "--", "-TOPSECRET")
    ok(code == 0 and ca.eval("return document.getElementById('pw').value") == "-TOPSECRET", "type -- -text: a value starting with -", raw)
    code, o, raw = bt("tAgA", "read")
    ok(code == 0 and "hello" not in raw and "TOPSECRET" not in raw, "read: no control's value in the answer", raw[-300:])
    refs = {c["name"]: c["ref"] for c in o.get("controls", [])}
    code, o, raw = bt("tAgA", "click", "#go")
    ok(code == 0 and ca.eval("return document.getElementById('msg').textContent") == "clicked", "click: the button changes the page text", raw)
    ca.eval("document.getElementById('msg').textContent = 'before'; return 1")
    code, o, raw = bt("tAgA", "click", refs.get("Go", "@999"))
    ok(code == 0 and ca.eval("return document.getElementById('msg').textContent") == "clicked", "click @ref from read", raw)
    code, o, raw = bt("tAgA", "type", refs.get("Notes", "@999"), "a note")
    ok(code == 0 and ca.eval("return document.getElementById('ed').innerText") == "a note", "type @ref into a contenteditable", raw)
    code, o, raw = bt("tAgA", "type", "#go", "x")
    ok(code == 1 and o.get("error") == "That element does not take text", "type into a button: refused", raw)
    code, o, raw = bt("tAgA", "click", ".dup")
    ok(code == 1 and o.get("error") == "2 elements match that selector, not 1", "a selector matching 2: refused with the count", raw)
    code, o, raw = bt("tAgA", "click", "#nothing")
    ok(code == 1 and o.get("error") == "0 elements match that selector, not 1", "a selector matching 0: refused with the count", raw)
    code, o, raw = bt("tAgA", "click", "a[[")
    ok(code == 1 and o.get("error") == "Not a valid CSS selector", "a bad selector: refused", raw)
    code, o, raw = bt("tAgA", "read", "--tab", "t999")
    ok(code == 1 and o.get("error") == "No page tab t999 in this space", "--tab of no page tab: refused", raw)

    # a file: link is cancelled by the page's own rules
    code, o, raw = bt("tAgA", "click", "#filelink")
    time.sleep(1)
    ok(code == 0 and ca.shown()["url"] == base + "/form" and ca.eval("return location.pathname") == "/form",
       "click on a file: link is cancelled", (raw, ca.st()["status"]))

    # key enter submits the form; an old ref is refused on the new page
    bt("tAgA", "type", "#name", "hello")
    code, o, raw = bt("tAgA", "key", "enter")
    ok(code == 0 and wait(lambda: ca.shown()["url"].startswith(base + "/second?q=hello") and not ca.shown()["loading"], 10),
       "key enter in the input submits its form", (raw, ca.shown()))
    code, o, raw = bt("tAgA", "click", refs.get("Go", "@999"))
    ok(code == 1 and "0 elements match that ref" in o.get("error", ""), "a ref from a read before navigation: refused", raw)

    # tabs, --tab, show, close
    code, o, raw = bt("tAgA", "open", "--tab", first, base + "/page")
    ok(code == 0 and o.get("tab") == first and o.get("title") == "Fixture page" and ca.st()["shown"] == tab,
       "open --tab loads that tab and keeps the shown one", (raw, ca.st()["shown"]))
    code, o, raw = bt("tAgA", "tabs")
    ok(code == 0 and [t["id"] for t in o.get("tabs", [])] == [first, tab] and o.get("tab") == tab, "tabs: both page tabs", raw)
    code, o, raw = bt("tAgA", "show", first)
    ok(code == 0 and ca.st()["shown"] == first, "show: that tab is shown", raw)
    bt("tAgA", "show", tab)

    # a screenshot of the shown page
    code, o, raw = bt("tAgA", "shot", T + "/shot1.png")
    png = open(T + "/shot1.png", "rb").read(8) if os.path.exists(T + "/shot1.png") else b""
    ok(code == 0 and o.get("file") == T + "/shot1.png" and png == b"\x89PNG\r\n\x1a\n", "shot: a PNG of the page", raw)
    ok("Agent: took a screenshot" in ca.st()["status"], "the status line shows the agent's action", ca.st()["status"])
    code, o, raw = bt("tAgA", "shot", T + "/missing/shot.png")
    ok(code == 1 and not os.path.exists(T + "/missing") and wait(lambda: not os.listdir(adir + "/answer"), 2),
       "shot into a missing folder: refused, the helper's PNG deleted", (raw, os.listdir(adir + "/answer")))
    ca.cmd("reload")
    ok(wait(lambda: "Agent:" not in ca.st()["status"], 5), "the person's next command clears the agent's status", ca.st()["status"])

    # the $BROWSER form and python's webbrowser open in the space's tab
    n = len(ca.st()["tabs"])
    code, o, raw = bt("tAgA", base + "/second?b=1")
    ok(code == 0 and o.get("url") == base + "/second?b=1" and len(ca.st()["tabs"]) == n + 1, "the $BROWSER form opens a new page tab", raw)
    for c in beat:
        c.write()
    r = subprocess.run(["/usr/bin/python3", "-I", "-m", "webbrowser", base + "/second?w=1"], capture_output=True, text=True, timeout=60,
                       env={"HOME": os.environ["HOME"], "PATH": abin + ":/usr/bin:/bin", "BROWSER": "browser-tab",
                            "HERDR_BROWSER_TAB_HOME": A.h, "HC_TERMINAL_ID": "tAgA"})
    ok(wait(lambda: ca.shown()["url"] == base + "/second?w=1", 10), "BROWSER=browser-tab python3 -m webbrowser opens it in the tab", (r.stdout, r.stderr))
    last = ca.st()["shown"]
    code, o, raw = bt("tAgA", "close", last)
    ok(code == 0 and last not in [t["id"] for t in o.get("tabs", [])] and last not in [t["id"] for t in ca.st()["tabs"]], "close: that page tab is closed", raw)

    # another space is never reached
    ok(cb.shown()["url"] == b_url and b_dirs() == b_before, "space B's page and folders are untouched by space A's commands", cb.st())
    code, o, raw = bt("tAgB", "read")
    ok(code == 0 and o.get("url") == b_url, "space B's own terminal reads space B", raw)

    # planted and stale files
    ask, answer = adir + "/ask", adir + "/answer"
    open(T + "/planted.json", "w").write(json.dumps({"op": "close", "tab": first}))
    os.symlink(T + "/planted.json", ask + "/symlinkaaaaaaaaa.json")
    os.mkfifo(ask + "/fifoaaaaaaaaaaaa.json")
    os.mkdir(ask + "/folderaaaaaaaaaa.json")
    open(ask + "/bigaaaaaaaaaaaaa.json", "w").write(json.dumps({"op": "tabs", "pad": "x" * (65 * 1024)}))
    open(ask + "/notjsonaaaaaaaaa.json", "w").write("{not json")
    for nm in ["a.json", ".x.json", "abcdefghij0123456.json"]:
        open(ask + "/" + nm, "w").write(json.dumps({"op": "tabs"}))
    open(ask + "/oldaskaaaaaaaaaa.json", "w").write(json.dumps({"op": "tabs"}))
    os.utime(ask + "/oldaskaaaaaaaaaa.json", (time.time() - 31, time.time() - 31))
    open(answer + "/oldanswaaaaaaaaa.json", "w").write("{}")
    os.utime(answer + "/oldanswaaaaaaaaa.json", (time.time() - 61, time.time() - 61))
    open(answer + "/newanswaaaaaaaaa.json", "w").write("{}")
    ca.write()
    gone = lambda nm: not os.path.lexists(ask + "/" + nm)
    ok(wait(lambda: all(gone(n) for n in ["symlinkaaaaaaaaa.json", "fifoaaaaaaaaaaaa.json", "bigaaaaaaaaaaaaa.json",
                                          "notjsonaaaaaaaaa.json", "oldaskaaaaaaaaaa.json"]), 5),
       "a symlink, a FIFO, an oversized, a non-JSON and a 31 s old ask are taken and deleted", os.listdir(ask))
    ok(A.pid() and os.path.exists(T + "/planted.json") and [t["id"] for t in ca.st()["tabs"]][0] == first,
       "the symlink was not followed: its target stays, the tab it named is open", ca.st()["tabs"])
    ans = sorted(os.listdir(answer))
    ok(ans == ["newanswaaaaaaaaa.json", "notjsonaaaaaaaaa.json"], "only the readable non-JSON ask is answered; an answer 61 s old is deleted", ans)
    ok(json.load(open(answer + "/notjsonaaaaaaaaa.json")) == {"ok": False, "error": "Not a request"}, "the non-JSON ask's answer")
    ok(os.path.isdir(ask + "/folderaaaaaaaaaa.json") and all(os.path.exists(ask + "/" + n) for n in ["a.json", ".x.json", "abcdefghij0123456.json"]),
       "a folder and names that are not ask names are left alone", os.listdir(ask))
    for nm in ["newanswaaaaaaaaa.json", "notjsonaaaaaaaaa.json"]:
        os.unlink(answer + "/" + nm)

    # the ask folders: 0755 made 0700; a symlink refused by the command and the helper
    os.chmod(bdir + "/ask", 0o755)
    code, o, raw = bt("tAgB", "tabs")
    ok(code == 0 and stat.S_IMODE(os.lstat(bdir + "/ask").st_mode) == 0o700, "an ask folder 0755 is made 0700", raw)
    os.makedirs(T + "/elsewhere-ask")
    os.rmdir(bdir + "/ask")
    os.symlink(T + "/elsewhere-ask", bdir + "/ask")
    code, o, raw = bt("tAgB", "tabs")
    ok(code == 1 and "not private" in o.get("error", "") and not os.listdir(T + "/elsewhere-ask"), "a symlinked ask folder: the command refuses", raw)
    open(T + "/elsewhere-ask/plantedbbbbbbbbb.json", "w").write(json.dumps({"op": "open", "url": base + "/second"}))
    n = len(cb.st()["tabs"])
    time.sleep(2)
    ok(os.path.exists(T + "/elsewhere-ask/plantedbbbbbbbbb.json") and len(cb.st()["tabs"]) == n and "space spAgB: ask folders refused" in A.log(),
       "a symlinked ask folder: the helper reads nothing through it", A.log()[-300:])
    os.unlink(bdir + "/ask")

    # a space the helper does not have open: its asks are never read
    ghost = A.state + "/spaces/spAgGhost"
    os.makedirs(ghost + "/ask", mode=0o700)
    open(ghost + "/ask/ghostaaaaaaaaaaa.json", "w").write(json.dumps({"op": "tabs"}))
    time.sleep(2)
    ok(os.path.exists(ghost + "/ask/ghostaaaaaaaaaaa.json") and not os.path.exists(ghost + "/answer"), "asks of a space not open are not read")

    # a helper that takes no asks (stopped here): no answer in 15 s is exit 3 and the ask is deleted
    hp = A.pid()
    os.kill(hp, signal.SIGSTOP)
    try:
        t0 = time.time()
        code, o, raw = bt("tAgA", "tabs")
        took = time.time() - t0
    finally:
        os.kill(hp, signal.SIGCONT)
    ok(code == 3 and o.get("error", "").startswith("No Browser tab is running") and 14 <= took <= 20
       and not [n for n in os.listdir(ask) if len(n) == 21 and not n.startswith(".") and os.path.isfile(ask + "/" + n)],
       "an ask not taken in 15 s: exit 3, deleted (%.1f s)" % took, (raw, os.listdir(ask)))
    code, o, raw = bt("tAgGone", "tabs")
    ok(code == 3 and not os.path.exists(A.state + "/spaces/spAgGone"), "a space with no Browser tab: exit 3, nothing written", raw)

    # the log names each ask, never the typed text, selectors, page text or query strings
    log = A.log()
    ok("space spAgA: agent type " in log and "space spAgA: agent shot " in log and "space spAgA: agent read %s %s/form" % (tab, base) in log,
       "helper.log has one line per ask", log[-600:])
    ok(not [w for w in ["hello", "TOPSECRET", "a note", "#name", ".dup", "FIXTEXT", "q=hello", "b=1", "w=1"] if w in log],
       "helper.log has no typed text, selector, page text or query string", [w for w in ["hello", "TOPSECRET", "#name", "q=hello"] if w in log])
    lsof = subprocess.run(["/usr/sbin/lsof", "-a", "-p", str(A.pid()), "-i"], capture_output=True, text=True).stdout
    ok(lsof.strip() == "", "the helper has no network socket after the asks", lsof)
    for c in [ca, cb]:
        c.close()
    a.write(shown=True)


def ext(c, op, timeout=10, **kw):
    """Runs one fixture-extension command through the page's content script; returns its answer (a dict) or None."""
    ext.n = getattr(ext, "n", 0) + 1
    n = ext.n
    cmd = dict(id=n, op=op, **kw)
    c.eval("document.documentElement.dataset.cmd = %s; return 1" % json.dumps(json.dumps(cmd)))

    def got():
        v = c.eval("return String(document.documentElement.getAttribute('data-res-%d'))" % n, 3)
        return v if v not in (None, "null") else None
    r = wait(got, timeout)
    try:
        return json.loads(r) if r else None
    except ValueError:
        return {"raw": r}


def extensions(A, base):
    """R20: extensions and native hosts named by the hook. Returns a function counting running fixture hosts."""
    X = os.path.join(T, "x")
    os.makedirs(X + "/hosts")
    os.makedirs(X + "/real")
    os.chmod(X, 0o755)

    def copy_ext(dst, mode=0o755):
        shutil.copytree(HERE + "/ext", dst)
        os.chmod(dst, mode)
        for f in os.listdir(dst):
            os.chmod(os.path.join(dst, f), 0o644)

    copy_ext(X + "/ext")
    copy_ext(X + "/ext-gw", 0o775)
    os.symlink(X + "/ext", X + "/ext-link")
    copy_ext(X + "/real/ext")
    os.symlink(X + "/real", X + "/linkparent")
    copy_ext(X + "/ext-unnamed")
    open(X + "/ext-file", "w").write("x")
    copy_ext(X + "/ext-gwman")
    os.chmod(X + "/ext-gwman/manifest.json", 0o664)
    copy_ext(X + "/ext-acl")
    subprocess.run(["/bin/chmod", "+a", "everyone allow write", X + "/ext-acl/content.js"], check=True)
    copy_ext(X + "/ext-inlink")
    os.symlink(X + "/ext/content.js", X + "/ext-inlink/extra.js")
    host = X + "/hosts/host"
    shutil.copy(HERE + "/native-host.py", host)
    os.chmod(host, 0o755)
    for name, mode in [("host-gw", 0o775), ("host-noexec", 0o644)]:
        shutil.copy(HERE + "/native-host.py", X + "/hosts/" + name)
        os.chmod(X + "/hosts/" + name, mode)
    os.symlink(host, X + "/hosts/host-link")
    os.makedirs(X + "/hosts-ow")
    os.chmod(X + "/hosts-ow", 0o757)
    shutil.copy(HERE + "/native-host.py", X + "/hosts-ow/host")
    os.chmod(X + "/hosts-ow/host", 0o755)
    os.makedirs(X + "/hosts/progdir")

    def manifest(name, path=host, typ="stdio", file=None, mode=0o644, pad=0):
        f = file or "%s/hosts/%s.json" % (X, name)
        m = {"name": name, "description": "fixture", "path": path, "type": typ, "allowed_origins": ["chrome-extension://none/"]}
        if pad:
            m["pad"] = "x" * pad
        open(f, "w").write(json.dumps(m))
        os.chmod(f, mode)
        return f

    man = {"fixture_host": manifest("fixture_host")}
    manifest("h_link", file=X + "/hosts/h_link_real.json")
    os.symlink(X + "/hosts/h_link_real.json", X + "/hosts/h_link.json")
    man["h_link"] = X + "/hosts/h_link.json"
    man["h_gw"] = manifest("h_gw", mode=0o664)
    os.makedirs(X + "/hosts/h_dir.json")
    man["h_dir"] = X + "/hosts/h_dir.json"
    os.mkfifo(X + "/hosts/h_fifo.json")
    man["h_fifo"] = X + "/hosts/h_fifo.json"
    man["h_big"] = manifest("h_big", pad=70000)
    open(X + "/hosts/h_notjson.json", "w").write("{not json")
    man["h_notjson"] = X + "/hosts/h_notjson.json"
    man["h_name"] = manifest("other", file=X + "/hosts/h_name.json")
    man2 = {"fixture_host": man["fixture_host"],
            "h_type": manifest("h_type", typ="socket"), "h_rel": manifest("h_rel", path="hosts/host"),
            "h_prog_link": manifest("h_prog_link", path=X + "/hosts/host-link"),
            "h_prog_gw": manifest("h_prog_gw", path=X + "/hosts/host-gw"),
            "h_prog_noexec": manifest("h_prog_noexec", path=X + "/hosts/host-noexec"),
            "h_prog_dir": manifest("h_prog_dir", path=X + "/hosts/progdir"),
            "h_prog_parent": manifest("h_prog_parent", path=X + "/hosts-ow/host")}
    nlog = A.h + "/native.log"

    def starts():
        try:
            return open(nlog).read().count("start ")
        except OSError:
            return 0

    def running():
        return len(subprocess.run(["/usr/bin/pgrep", "-f", host + " "], capture_output=True, text=True).stdout.split())

    exts = [X + "/ext-link", X + "/linkparent/ext", X + "/ext-gw", X + "/ext-file", X + "/ext",
            X + "/ext-gwman", X + "/ext-acl", X + "/ext-inlink"]
    A.hook_out({"cookies": [], "extensions": exts, "nativeHosts": man})
    e1 = Copy(A, "spExt1")
    ok(wait(lambda: e1.shown(), 20), "R20 a space with extensions opens", e1.st())
    e1.nav(base + "/page", "Fixture page")
    runs = wait(lambda: e1.eval("return document.documentElement.dataset.extRuns || ''") or None, 5)
    ok(runs == "1", "R20.4 the named extension's content script runs, once", runs)
    lg = A.log()
    for i, why in [(1, "not its real path"), (2, "not its real path"), (3, "owner or mode"), (4, "not a folder"),
                   (6, "a file inside: owner or mode"), (7, "a file inside: ACL allows writing"), (8, "a file inside: not a file")]:
        ok("space spExt1: extension %d refused: %s" % (i, why) in lg, "R20.2 extension %d (%s) refused: %s" % (i, exts[i - 1][len(X):], why))
    ok("space spExt1: extension 5 loaded" in lg and "ext-unnamed" not in lg, "R20.4 only the trusted named extension loads", lg[-800:])

    r = ext(e1, "send", host="fixture_host", msg={"mode": "echo", "marker": "SECRETMSG"})
    ok(r and r.get("ok", {}).get("echo", {}).get("marker") == "SECRETMSG", "R20.6 sendNativeMessage reaches the host and gets its reply", r)
    origin = (r or {}).get("ok", {}).get("origin") or ""
    ok(origin.endswith("/") and "://" in origin, "R20.6 the host gets the extension's base URL as its argument", origin)
    r = ext(e1, "connect", host="fixture_host", msg={"mode": "echo", "marker": "SECRETMSG"})
    ok(r and r.get("ok", {}).get("echo", {}).get("marker") == "SECRETMSG", "R20.6 connectNative reaches the host and gets its reply", r)
    ok(wait(lambda: running() == 0, 5), "R20.6 hosts are killed after the reply and after the port disconnects", running())

    r = ext(e1, "tabs")
    st = e1.st()
    tabs = (r or {}).get("ok") or []
    active = [t for t in tabs if t.get("active")]
    ok(len(tabs) == len(st["tabs"]) and len(active) == 1 and active[0]["url"] == e1.shown()["url"],
       "R20.5 tabs.query sees the space's tabs, the shown one active", (r, st["tabs"]))

    for mode, kind in [("oversize", "oversize"), ("huge", "oversize"), ("truncated", "truncated"),
                       ("truncheader", "truncated"), ("notjson", "notJSON"), ("zero", "notJSON")]:
        before = A.log().count("bad frame (%s)" % kind)
        r = ext(e1, "send", host="fixture_host", msg={"mode": mode})
        ok(r and "error" in r and "ok" not in r, "R20.6 a %s frame: sendNativeMessage gets an error" % mode, r)
        ok(wait(lambda: A.log().count("bad frame (%s)" % kind) > before, 3), "R20.6 a %s frame is logged as %s" % (mode, kind))
        ok(wait(lambda: running() == 0, 5), "R20.6 the host that sent a %s frame is killed" % mode, running())
    r = ext(e1, "send", host="fixture_host", msg={"mode": "goodbad", "marker": 7})
    ok(r and (r.get("ok") or {}).get("echo", {}).get("marker") == 7, "R20.6 a reply then a bad frame in one write: the reply arrives", r)
    ok(wait(lambda: running() == 0, 5), "R20.6 the host that sent the bad frame after its reply is killed", running())
    r = ext(e1, "connect", host="fixture_host", msg={"mode": "notjson"})
    ok(r and r.get("disconnected"), "R20.6 a bad frame on a port disconnects it", r)
    r = ext(e1, "send", host="fixture_host", msg={"mode": "exit"})
    ok(r and "error" in r, "R20.6 a host that ends without answering: an error", r)
    t0 = time.time()
    r = ext(e1, "send", host="fixture_host", msg={"mode": "silent"})
    took = time.time() - t0
    ok(r and "error" in r and 1.5 <= took <= 6, "R20.6 a host that never answers: an error after the limit (%.1f s)" % took, r)
    ok(wait(lambda: running() == 0, 5), "R20.6 the silent host is killed", running())
    r = ext(e1, "send", host="fixture_host", msg={"mode": "echo"})
    ok(r and r.get("ok", {}).get("echo"), "R20.6 the next call works after the bad ones", r)
    ok(A.pid() is not None, "R20.6 the helper is still running")

    n0 = starts()
    r = ext(e1, "send", host="unnamed_host", msg={"mode": "echo"})
    ok(r and "error" in r and starts() == n0, "R20.6 a host the hook did not name: an error, nothing started", r)
    r = ext(e1, "connect", host="unnamed_host", msg={"mode": "echo"})
    ok(r and r.get("disconnected") and starts() == n0, "R20.6 connectNative to an unnamed host: disconnected, nothing started", r)
    for name, why in [("h_link", "manifest not its real path"), ("h_gw", "manifest owner or mode"), ("h_dir", "manifest not a file"),
                      ("h_fifo", "manifest not a file"), ("h_big", "manifest not a valid manifest"),
                      ("h_notjson", "manifest not a valid manifest"), ("h_name", "manifest not a valid manifest")]:
        r = ext(e1, "send", host=name, msg={"mode": "echo"})
        ok(r and "error" in r and starts() == n0 and ("native host %s refused: %s" % (name, why)) in A.log(),
           "R20.3 host %s refused (%s), nothing started" % (name, why), (r, A.log()[-300:]))

    r = ext(e1, "hold", host="fixture_host", n=17, msg={"mode": "silent"}, timeout=15)
    ok(r and r.get("ok") == 1, "R20.6 17 ports at once: the 17th is refused", r)
    ok(wait(lambda: running() == 16, 5), "R20.6 16 hosts run", running())
    ext(e1, "release")
    ok(wait(lambda: running() == 0, 5), "R20.6 disconnecting the ports kills their hosts", running())
    ext(e1, "hold", host="fixture_host", n=1, msg={"mode": "silent"})
    hp = wait(lambda: subprocess.run(["/usr/bin/pgrep", "-f", host + " "], capture_output=True, text=True).stdout.split(), 5)
    if hp:
        os.kill(int(hp[0]), signal.SIGTERM)
    ok(hp and wait(lambda: running() == 0, 5), "R20.6 a host ends on a plain SIGTERM", running())
    ext(e1, "release")
    ext(e1, "hold", host="fixture_host", n=1, msg={"mode": "noread"})
    ok(wait(lambda: running() == 1, 5), "R20.6 a host that stops reading runs")
    r = ext(e1, "post", size=4 << 20)
    t0 = time.time()
    r2 = ext(e1, "tabs")
    ok(r and r2 and r2.get("ok") and time.time() - t0 < 5, "R20.6 a 4 MiB message to a host that does not read: the helper stays responsive", (r, r2))
    ext(e1, "release")
    ok(wait(lambda: running() == 0, 5), "R20.6 its host is killed on disconnect", running())

    n_tabs = len(e1.st()["tabs"])
    r = ext(e1, "create", url=base + "/second")
    ok(wait(lambda: len(e1.st()["tabs"]) == n_tabs + 1 and e1.shown()["url"] == base + "/second", 5),
       "R20.5 tabs.create opens a page tab in the space", (r, e1.st()["tabs"]))
    e1.nav(base + "/page", "Fixture page")
    n_tabs = len(e1.st()["tabs"])
    r = ext(e1, "create", url="file:///etc/hosts")
    time.sleep(0.5)
    ok(r and "error" in r and len(e1.st()["tabs"]) == n_tabs, "R20.5 tabs.create with a file: URL is refused", r)
    r = ext(e1, "update", url="file:///etc/hosts")
    time.sleep(0.5)
    ok(r and "error" in r and e1.shown()["url"] == base + "/page", "R20.5 tabs.update to a file: URL is refused", r)
    r = ext(e1, "update", url=base + "/second")
    ok(wait(lambda: e1.shown()["url"] == base + "/second", 5), "R20.5 tabs.update to an http URL loads it", r)
    e1.nav(base + "/page", "Fixture page")

    A.hook_out({"cookies": [], "extensions": [X + "/ext"], "nativeHosts": man2})
    e2 = Copy(A, "spExt2")
    ok(wait(lambda: e2.shown(), 20), "R20 a second extension space opens", e2.st())
    e2.nav(base + "/page", "Fixture page")
    wait(lambda: e2.eval("return document.documentElement.dataset.extRuns || ''") == "1", 5)
    n0 = starts()
    for name, why in [("h_type", "manifest not a valid manifest"), ("h_rel", "manifest not a valid manifest"),
                      ("h_prog_link", "program not its real path"), ("h_prog_gw", "program owner or mode"),
                      ("h_prog_noexec", "program not executable"), ("h_prog_dir", "program not a file"),
                      ("h_prog_parent", "program parent owner or mode")]:
        r = ext(e2, "send", host=name, msg={"mode": "echo"})
        ok(r and "error" in r and starts() == n0 and ("native host %s refused: %s" % (name, why)) in A.log(),
           "R20.3 host %s refused (%s), nothing started" % (name, why), (r, A.log()[-300:]))
    r = ext(e2, "send", host="fixture_host", msg={"mode": "echo"})
    ok(r and r.get("ok", {}).get("echo"), "R20.6 the second space's named host works", r)
    e2.close()

    ok("SECRETMSG" not in A.log(), "R20.6 no message contents in the log")
    A.hook_out({"cookies": []})
    ext(e1, "hold", host="fixture_host", n=1, msg={"mode": "silent"})
    ok(wait(lambda: running() == 1, 5), "R20.6 a held host runs until the helper quits")
    e1.close()
    W = X + "/watched"
    open(W, "w").write("1")
    good = {"cookies": [], "extensions": [X + "/ext"], "nativeHosts": {"fixture_host": man["fixture_host"]}, "watch": [W]}
    return running, good


if __name__ == "__main__":
    main()
