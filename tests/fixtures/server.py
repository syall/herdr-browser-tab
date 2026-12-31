#!/usr/bin/python3 -I
# Test pages for helper.sh on 127.0.0.1 only. Writes its port to argv[1].
import http.server
import sys
import urllib.parse

PAGES = {
    "/page": """<!doctype html><title>Fixture page</title>
<input id=f value=""><a id=blank href="/second" target="_blank">new</a>
<button id=open onclick="window.w = window.open('/second')">open</button>
<input type=file id=file>""",
    "/second": "<!doctype html><title>Second page</title><p>second</p>",
    "/autopopup": "<!doctype html><title>Auto popup</title><script>window.open('/second')</script>",
    "/form": """<!doctype html><title>Form page</title>
<p id=msg>before</p><p>Fixture text FIXTEXT</p>
<form id=form action=/second method=get><label for=name>Name</label><input id=name name=q><input id=pw type=password placeholder=Password></form>
<button id=go onclick="document.getElementById('msg').textContent = 'clicked'">Go</button>
<button class=dup>A</button><button class=dup>B</button>
<a id=next href=/second>Next page</a> <a id=filelink href="file:///etc/hosts">File link</a>
<div id=ed contenteditable=true aria-label=Notes></div>""",
    "/fileframe": "<!doctype html><title>File frame</title><iframe src='file:///etc/hosts'></iframe>",
    "/app": """<!doctype html><title>App page</title>
<form id=login action=/login method=post><input name=u value=x></form>
<form id=stop action=/stop method=post><input name=u value=x></form>
<form id=blankpost action=about:blank method=post><input name=u value=x></form>
<form id=datapost action="data:text/html,x" method=post><input name=u value=x></form>""",
    "/home": "<!doctype html><title>Home page</title><p>home</p>",
}


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body, headers=()):
        b = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path in PAGES:
            return self.send(200, PAGES[u.path])
        if u.path == "/setcookie":
            name = q.get("name", ["c"])[0]
            return self.send(200, "<title>Cookie set</title>ok", [("Set-Cookie", "%s=1; Path=/; Max-Age=86400" % name)])
        if u.path == "/setsession":
            return self.send(200, "<title>Session set</title>ok", [("Set-Cookie", "SESSNAME=SESSVAL1; Path=/; SameSite=Lax"),
                                                                     ("Set-Cookie", "SESSHTTP=SESSVAL2; Path=/; HttpOnly")])
        if u.path == "/delsession":
            return self.send(200, "<title>Session deleted</title>ok", [("Set-Cookie", "SESSNAME=; Path=/; Max-Age=0")])
        if u.path == "/basic":
            return self.send(401, "<title>Need auth</title>no", [("WWW-Authenticate", 'Basic realm="fixture"')])
        if u.path == "/download":
            return self.send(200, "file body", [("Content-Disposition", 'attachment; filename="../../evil name.txt"')])
        return self.send(404, "<title>Not found</title>")

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        u = urllib.parse.urlparse(self.path)
        if u.path == "/login":
            return self.send(303, "", [("Location", "/home")])
        if u.path == "/stop":
            return self.send(200, "<!doctype html><title>Stay signed in</title><p>stop</p>")
        return self.send(404, "<title>Not found</title>")


s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(s.server_address[1]))
s.serve_forever()
