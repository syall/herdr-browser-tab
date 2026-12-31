// Tests of helper/Core.swift: swiftc -parse-as-library Core.swift CoreTests.swift
import Foundation

@main
struct CoreTests {
  static var pass = 0, fail = 0
  static func ok(_ c: Bool, _ name: String) {
    if c { pass += 1 } else { fail += 1; print("FAIL \(name)") }
  }
  static func json(_ s: String) -> Data { Data(s.utf8) }

  static func main() {
    keys(); uuid(); addresses(); hook(); negotiate(); inputs(); chords(); placement(); crashes()
    extensionKeys(); owners(); manifests(); frames(); agents(); sessionCookies(); privateFiles(); stores()
    print("core: \(pass) passed, \(fail) failed")
    exit(fail == 0 ? 0 : 1)
  }

  // R3
  static func keys() {
    for k in ["sp1", "a_b-c", "mac-mini@sp_2", String(repeating: "a", count: 64), "_x"] { ok(Core.validKey(k), "key \(k)") }
    let hostile = ["", ".", "..", "a/../b", "/abs", "../x", "-x", "--help", "a b", "a\nb", String(repeating: "a", count: 65),
                   "sp1/", "m/sp1/x", "m/", "/sp1", "@x", "x@", "a@b@c", "é", "sp1;rm", "sp1\u{0}", "m@-x", "a/b"]
    for k in hostile { ok(!Core.validKey(k), "hostile key \(k.debugDescription) refused") }
  }

  // R2
  static func uuid() {
    let a = Core.storeUUID(key: "sp1"), a2 = Core.storeUUID(key: "sp1"), b = Core.storeUUID(key: "sp2")
    ok(a == a2, "store uuid stable")
    ok(a != b, "store uuid differs per key")
    ok(Core.storeUUID(key: "sp1", salt: "/tmp/t") != a, "salt changes the uuid")
    let s = a.uuidString
    ok(Array(s)[14] == "8", "version 8 (\(s))")
    ok("89AB".contains(Array(s)[19]), "RFC 9562 variant (\(s))")
  }

  // R5
  static func addresses() {
    let refused = ["javascript:alert(1)", "JavaScript:alert(1)", " javascript:x", "file:///etc/hosts", "FILE:///x",
                   "data:text/html,x", "blob:https://a/x", "view-source:https://a", "about:config", "ftp://a", "intent://a",
                   "slack://x", "https://", "http:///x", "https://a b", "https://a\u{0}b", "-https://a", "", "  ", "https://user@evil.test",
                   "//example.test",
                   "https://%", "https://a%", "https://a%zz", "https://a%2", "https://%4", "a%zz.test",
                   "https://a:0", "https://a:00000", "https://a:65536", "https://a:99999", "example.test:0", "localhost:70000",
                   "http://127.0.0.1:65536/x"]
    for t in refused {
      if case .url(let u) = Core.address(t) { ok(false, "address \(t.debugDescription) refused, got \(u)") } else { ok(true, "") }
    }
    let kept: [(String, String)] = [("HTTPS://Example.test", "https://Example.test"), ("  example.test  ", "https://example.test"),
                                    ("localhost:3000", "http://localhost:3000"), ("127.0.0.1", "http://127.0.0.1"),
                                    ("about:blank", "about:blank"), ("example.test:8443/x", "https://example.test:8443/x"),
                                    ("https://a:65535", "https://a:65535"), ("localhost:1", "http://localhost:1"),
                                    ("https://a%41b", "https://a%41b"), ("https://a/%zz", "https://a/%zz")]
    for (_, w) in kept { ok(URL(string: w) != nil, "kept address \(w) is a URL") }
    for (t, w) in kept { ok(Core.address(t) == .url(w), "address \(t.debugDescription) -> \(w), got \(Core.address(t))") }
    ok(Core.mainFrameAllowed(URL(string: "https://example.test/")), "main frame https")
    ok(Core.mainFrameAllowed(URL(string: "about:blank")), "main frame about:blank")
    for u in ["file:///etc/hosts", "mailto:a@example.test", "slack://open", "data:text/html,x", "about:config", "javascript:x"] {
      ok(!Core.mainFrameAllowed(URL(string: u)), "main frame \(u) refused")
    }
    ok(!Core.subframeAllowed(URL(string: "file:///etc/hosts")), "file iframe refused")
    ok(Core.subframeAllowed(URL(string: "about:srcdoc")), "srcdoc iframe allowed")
    ok(Core.logURL(URL(string: "https://u:p@example.test/a?token=1#x")) == "https://example.test/a", "log URL has no query")
  }

  // R10
  static func hook() {
    ok(Core.parseHook(json("not json")) == .failure(.notJSON), "bad JSON")
    ok(Core.parseHook(json("[1]")) == .failure(.notObject), "not an object")
    ok(Core.parseHook(json("\"x\"")) == .failure(.notObject), "a string")
    let bad = """
    {"cookies": [
      {"name": 7, "value": "v", "domain": "example.test"},
      {"name": "", "value": "v", "domain": "example.test"},
      {"name": "a=b", "value": "v", "domain": "example.test"},
      {"name": "a;b", "value": "v", "domain": "example.test"},
      {"name": "a b", "value": "v", "domain": "example.test"},
      {"name": "a\\nb", "value": "v", "domain": "example.test"},
      {"name": "n", "value": "v;x", "domain": "example.test"},
      {"name": "n", "value": "v\\rx", "domain": "example.test"},
      {"name": "n", "value": "v", "domain": ""},
      {"name": "n", "value": "v", "domain": "example.test", "expires": "soon"},
      {"name": "n", "value": "v", "domain": "example.test", "expires": 1e309},
      {"name": "n", "value": "v", "domain": "example.test", "secure": "yes"},
      {"name": "good", "value": "v=1", "domain": ".example.test", "secure": true, "httpOnly": true, "expires": 1900000000},
      {"name": "sess", "value": "", "domain": "127.0.0.1"}
    ], "watch": ["rel/path", "", 7, "/abs/file"], "args": ["--x"], "other": 1}
    """
    if case .success(let r) = Core.parseHook(json(bad)) {
      ok(r.cookies.map { $0.name } == ["good", "sess"], "only valid cookies kept: \(r.cookies.map { $0.name })")
      ok(r.cookies.first == Core.CookieSpec(name: "good", value: "v=1", domain: ".example.test", path: "/", secure: true, httpOnly: true, expires: 1900000000), "cookie mapped")
      ok(r.cookies.last?.expires == nil, "no expires: session cookie")
      ok(r.watch == ["/abs/file"], "watch keeps absolute paths only: \(r.watch)")
    } else { ok(false, "hook output parsed") }
    // NaN cannot be written in JSON; a NaN from any source is refused by the same finite check.
    ok(Core.cookie(["name": "n", "value": "v", "domain": "d", "expires": Double.nan]) == nil, "NaN expires refused")
    let many = "{\"cookies\": [" + (0..<501).map { "{\"name\": \"c\($0)\", \"value\": \"v\", \"domain\": \"example.test\"}" }.joined(separator: ",") + "]}"
    if case .success(let r) = Core.parseHook(json(many)) { ok(r.cookies.count == 500, "501 cookies: 500 used") } else { ok(false, "501 parsed") }
    let watches = "{\"watch\": [" + (0..<20).map { "\"/w\($0)\"" }.joined(separator: ",") + "]}"
    if case .success(let r) = Core.parseHook(json(watches)) { ok(r.watch.count == 16, "16 watches used") } else { ok(false, "watch parsed") }
  }

  static func negotiate() {
    let pats = ["https://.example.test", "*", ".example.test", "http://x", "https://", "https://*.x", "https://host.test"].compactMap { Core.NegotiatePattern($0) }
    ok(pats.count == 2, "only https://host and https://.domain kept: \(pats)")
    for h in ["a.example.test", "example.test", "EXAMPLE.TEST", "b.a.example.test", "host.test"] {
      ok(Core.negotiate(scheme: "https", host: h, patterns: pats) == .performDefault, "\(h) may use Kerberos")
    }
    for h in ["evilexample.test", "example.test.evil.test", "a.host.test", "other.test"] {
      ok(Core.negotiate(scheme: "https", host: h, patterns: pats) == .reject, "\(h) rejected")
    }
    ok(Core.negotiate(scheme: "http", host: "a.example.test", patterns: pats) == .reject, "http rejected")
    ok(Core.negotiate(scheme: "https", host: "a.example.test", patterns: []) == .reject, "no list: never")
  }

  // R14
  static func inputs() {
    ok(Core.validInputName("abcdefghij012345.json"), "valid name")
    for n in ["../x.json", ".x.json", "ABCDEFGHIJKLMNOP.json", "abc.json", "a/b", "abcdefghij0123456.json", "abcdefghij01234.json", "abcdefghij012345.jsonx", "abcdefghij01234-.json"] {
      ok(!Core.validInputName(n), "name \(n) refused")
    }
    let good = """
    {"v": 1, "key": "sp1", "shown": true, "visible": true, "focus": true, "stale": false,
     "window": {"x": 0, "y": 33, "w": 1728, "h": 1084}, "page": {"x": 269, "y": 151, "w": 1002, "h": 660},
     "keys": [{"keys": "cmd-t", "action": "my-tabs.new-tab"}, {"keys": "cmd-1", "action": "tab.select:1"},
              {"keys": "cmd-x", "action": "app.quit;rm"}, {"keys": "cmd-y", "action": "../x"}],
     "cmds": [{"n": 1, "t": "nav", "url": "https://example.test"}, {"n": 2, "t": "eval", "js": "1"}, {"n": 3, "t": "bogus"}, {"n": 4, "t": "terminate"}, {"n": 5, "t": "hideApp"}]}
    """
    if let i = Core.parseInput(json(good)) {
      ok(i.placeable && i.shown && i.focus, "input read")
      ok(i.bindings.map { $0.action } == ["my-tabs.new-tab", "tab.select:1"], "bad actions skipped: \(i.bindings.map { $0.action })")
      ok(i.cmds.map { $0.n } == [1], "eval only with the test switch, unknown dropped")
    } else { ok(false, "good input parsed") }
    ok(Core.parseInput(json(good), allowEval: true)?.cmds.map { $0.n } == [1, 2, 4, 5], "eval, terminate and hideApp with the test switch")
    ok(Core.parseInput(json(good), allowEval: true)?.cmds.last?.cmd == .testHideApp, "hideApp parsed")
    ok(Core.parseInput(json(good.replacingOccurrences(of: "\"sp1\"", with: "\"../x\""))) == nil, "bad key refused")
    for g in ["{\"x\": 0, \"y\": 0, \"w\": 0, \"h\": 5}", "{\"x\": 1e9, \"y\": 0, \"w\": 5, \"h\": 5}", "{\"x\": 0, \"y\": 0, \"w\": -5, \"h\": 5}",
              "{\"x\": \"0\", \"y\": 0, \"w\": 5, \"h\": 5}", "{\"x\": 0, \"y\": 0, \"w\": 5, \"h\": 20001}", "null"] {
      let t = good.replacingOccurrences(of: "{\"x\": 269, \"y\": 151, \"w\": 1002, \"h\": 660}", with: g)
      ok(Core.parseInput(json(t))?.placeable == false, "page \(g) not placeable")
    }
    ok(Core.rect(["x": Double.nan, "y": 0, "w": 5, "h": 5]) == nil, "NaN rect refused")
    let big = "{\"v\": 1, \"key\": \"sp1\", \"pad\": \"" + String(repeating: "x", count: 300 * 1024) + "\"}"
    ok(Core.parseInput(json(big)) == nil, "300 KiB refused")
    let manyKeys = "{\"v\": 1, \"key\": \"sp1\", \"keys\": [" + (0..<501).map { _ in "{\"keys\": \"cmd-t\", \"action\": \"a.b\"}" }.joined(separator: ",") + "]}"
    ok(Core.parseInput(json(manyKeys))?.bindings.count == 500, "501 bindings: 500 used")
  }

  // R8
  static func chords() {
    ok(Core.Chord("cmd-shift-]") == Core.Chord(cmd: true, ctrl: false, alt: false, shift: true, key: "]"), "cmd-shift-]")
    ok(Core.Chord("cmd--") == Core.Chord(cmd: true, ctrl: false, alt: false, shift: false, key: "-"), "cmd--")
    ok(Core.Chord("ctrl-tab")?.key == "tab", "ctrl-tab")
    ok(Core.Chord("f2") == Core.Chord(cmd: false, ctrl: false, alt: false, shift: false, key: "f2"), "f2")
    ok(Core.Chord("cmd-alt-shift-left") == Core.Chord(cmd: true, ctrl: false, alt: true, shift: true, key: "left"), "cmd-alt-shift-left")
    ok(Core.Chord("") == nil && Core.Chord("cmd-a b") == nil, "bad chords")
    let t = Core.chords(keyCode: 17, unshifted: "t", shifted: "T", cmd: true, ctrl: false, alt: false, shift: false)
    ok(t.contains(Core.Chord("cmd-t")!), "Cmd-T press")
    let plus = Core.chords(keyCode: 24, unshifted: "=", shifted: "+", cmd: true, ctrl: false, alt: false, shift: true)
    ok(plus.contains(Core.Chord("cmd-+")!) && plus.contains(Core.Chord("cmd-shift-=")!), "Cmd-Shift-= is cmd-+")
    let left = Core.chords(keyCode: 123, unshifted: "", shifted: "", cmd: true, ctrl: false, alt: true, shift: false)
    ok(left == [Core.Chord("cmd-alt-left")!], "named key")
  }

  // R6, R7
  static func placement() {
    let w = Core.Rect(x: 224, y: 165, w: 1280, h: 820), p = Core.Rect(x: 269, y: 151, w: 1002, h: 660)
    ok(Core.panelFrame(window: w, page: p, primaryHeight: 1117) == Core.Rect(x: 493, y: 141, w: 1002, h: 660), "frame flipped on the primary screen")
    // A second display left of and above the primary: negative CG coordinates.
    ok(Core.panelFrame(window: Core.Rect(x: -1920, y: -1080, w: 1920, h: 1080), page: Core.Rect(x: 10, y: 20, w: 100, h: 50), primaryHeight: 1117)
       == Core.Rect(x: -1910, y: 1117 + 1080 - 70, w: 100, h: 50), "multi-display offsets")
    ok(Core.windowMatches(reported: w, candidates: [Core.Rect(x: 0, y: 0, w: 1728, h: 33), w]), "window frame matches")
    ok(!Core.windowMatches(reported: w, candidates: [Core.Rect(x: 230, y: 165, w: 1280, h: 820)]), "moved window differs")
    ok(!Core.windowMatches(reported: w, candidates: []), "no window")
    var i = Core.Input(key: "sp1"); i.shown = true; i.visible = true; i.focus = true; i.window = w; i.page = p
    let f = Core.ShowFacts(herdrOrHelperFront: true, panelKey: false, windowMatches: true)
    ok(Core.mayShow(i, f), "shows")
    var j = i; j.shown = false; ok(!Core.mayShow(j, f), "hidden: tab not shown")
    j = i; j.visible = false; ok(!Core.mayShow(j, f), "hidden: window not visible")
    ok(!Core.mayShow(i, Core.ShowFacts(herdrOrHelperFront: false, panelKey: false, windowMatches: true)), "hidden: another app in front")
    j = i; j.stale = true; ok(!Core.mayShow(j, f), "hidden: stale origin")
    ok(!Core.mayShow(i, Core.ShowFacts(herdrOrHelperFront: true, panelKey: false, windowMatches: false)), "hidden: window frame differs")
    j = i; j.focus = false; ok(!Core.mayShow(j, f), "hidden: keyboard in a Herdr overlay")
    ok(Core.mayShow(j, Core.ShowFacts(herdrOrHelperFront: true, panelKey: true, windowMatches: true)), "shown: keyboard in the page")
    j = i; j.page = nil; ok(!Core.mayShow(j, f), "hidden: invalid geometry")
  }

  // A page whose content process keeps crashing is reloaded at most 3 times a minute.
  static func crashes() {
    var times: [Double] = []
    var reloads: [Bool] = []
    for t in [0.0, 10, 20, 30, 40] {
      let r = Core.crashReload(times, now: t)
      times = r.times
      reloads.append(r.reload)
    }
    ok(reloads == [true, true, true, false, false], "3 reloads within a minute, then none: \(reloads)")
    ok(Core.crashReload(times, now: 61).reload, "a crash a minute after the first is reloaded again")
    ok(Core.crashReload([0, 1, 2], now: 120).times.count == 1, "old crashes are forgotten")
  }

  static func quoted(_ s: String) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: [s]), as: UTF8.self).dropFirst().dropLast().description
  }

  // R20.1: the hook's extensions and nativeHosts keys
  static func extensionKeys() {
    let hostilePaths = ["\"\"", "\"rel/x\"", "\"~/x\"", "\"-x\"", "\"/a/../b\"", "\"/a/./b\"", "\"/a//b\"", "\"/a/\"", "\"/\"",
                        "\"/a\\nb\"", "\"/a\\u0000b\"", "\"/a\\u007fb\"", "\"/" + String(repeating: "a", count: 1024) + "\"", "7", "null", "[\"/x\"]"]
    let ext = "{\"extensions\": [" + hostilePaths.joined(separator: ",") + ", \"/ok/one\", \"/ok/a b/Resources\"]}"
    if case .success(let r) = Core.parseHook(json(ext)) {
      ok(r.extensions == ["/ok/one", "/ok/a b/Resources"], "only clean extension paths kept: \(r.extensions)")
    } else { ok(false, "extensions parsed") }
    for bad in ["\"/x\"", "{\"a\": \"/x\"}", "7", "null"] {
      if case .success(let r) = Core.parseHook(json("{\"extensions\": " + bad + ", \"nativeHosts\": [\"/x\"]}")) {
        ok(r.extensions.isEmpty && r.nativeHosts.isEmpty, "extensions \(bad) / nativeHosts as a list: skipped")
      } else { ok(false, "wrong types parsed") }
    }
    if case .success(let r) = Core.parseHook(json("{\"nativeHosts\": \"/x\"}")) { ok(r.nativeHosts.isEmpty, "nativeHosts as a string: skipped") }
    let nine = "{\"extensions\": [" + (0..<9).map { "\"/e\($0)\"" }.joined(separator: ",") + "]}"
    if case .success(let r) = Core.parseHook(json(nine)) { ok(r.extensions.count == 8, "9 extensions: 8 used") }
    let names = ["", "A", "a-b", "a..b", ".a", "a.", "a/b", "../x", "a b", String(repeating: "a", count: 129)]
    var hosts = names.map { quoted($0) + ": \"/m/x.json\"" }
    hosts += ["\"good_one\": \"/m/a.json\"", "\"com.example.host\": \"/m/b.json\"", "\"badpath\": \"m/rel.json\"",
              "\"badtype\": 7", "\"dots\": \"/m/../x.json\""]
    if case .success(let r) = Core.parseHook(json("{\"nativeHosts\": {" + hosts.joined(separator: ",") + "}}")) {
      ok(r.nativeHosts == ["good_one": "/m/a.json", "com.example.host": "/m/b.json"], "only valid host names and clean paths kept: \(r.nativeHosts)")
    } else { ok(false, "nativeHosts parsed") }
    let nineHosts = "{\"nativeHosts\": {" + (0..<9).map { "\"h\($0)\": \"/m/\($0).json\"" }.joined(separator: ",") + "}}"
    if case .success(let r) = Core.parseHook(json(nineHosts)) { ok(r.nativeHosts.count == 8 && r.nativeHosts["h8"] == nil, "9 hosts: the first 8 by name used") }
    ok(Core.validHostName(String(repeating: "a", count: 128)), "a 128-character host name")
    for c in ["\u{80}", "\u{85}", "\u{9B}", "\u{9F}", "\u{1F}", "\u{7F}"] { ok(!Core.cleanPath("/a" + c + "b"), "a path with control \(c.unicodeScalars.first!.value): refused") }
    ok(Core.cleanPath("/a\u{A0}b/é"), "a path with U+00A0 and é: kept")
    ok(Core.cleanPath("/" + String(repeating: "a", count: 1023)) && !Core.cleanPath("/" + String(repeating: "a", count: 1024)), "1024 bytes at most")
    if case .success(let r) = Core.parseHook(json("{\"cookies\": []}")) { ok(r.extensions.isEmpty && r.nativeHosts.isEmpty, "no keys: none") }
  }

  // R20.2: owner and write bits
  static func owners() {
    ok(Core.trustedOwner(uid: 503, mode: 0o40755, me: 503), "mine, 0755")
    ok(Core.trustedOwner(uid: 0, mode: 0o100755, me: 503), "root's, 0755")
    ok(!Core.trustedOwner(uid: 501, mode: 0o40755, me: 503), "someone else's: refused")
    ok(!Core.trustedOwner(uid: 503, mode: 0o40775, me: 503), "group-writable: refused")
    ok(!Core.trustedOwner(uid: 0, mode: 0o100757, me: 503), "world-writable: refused")
    ok(!Core.trustedOwner(uid: 0, mode: 0o41777, me: 503), "sticky world-writable: refused")
  }

  // R20.3: manifests
  static func manifests() {
    let good = "{\"name\": \"h\", \"type\": \"stdio\", \"path\": \"/bin/h\", \"allowed_origins\": [\"chrome-extension://x/\"]}"
    ok(Core.parseManifest(json(good), name: "h") == "/bin/h", "a good manifest gives its path")
    for (bad, why) in [("{not", "not JSON"), ("[1]", "not an object"), ("\"x\"", "a string"),
                       ("{\"name\": \"other\", \"type\": \"stdio\", \"path\": \"/bin/h\"}", "another name"),
                       ("{\"type\": \"stdio\", \"path\": \"/bin/h\"}", "no name"),
                       ("{\"name\": \"h\", \"type\": \"socket\", \"path\": \"/bin/h\"}", "type not stdio"),
                       ("{\"name\": \"h\", \"path\": \"/bin/h\"}", "no type"),
                       ("{\"name\": \"h\", \"type\": \"stdio\", \"path\": \"bin/h\"}", "a relative path"),
                       ("{\"name\": \"h\", \"type\": \"stdio\", \"path\": \"/bin/../h\"}", "an unclean path"),
                       ("{\"name\": \"h\", \"type\": \"stdio\", \"path\": 7}", "a path not a string"),
                       ("{\"name\": \"h\", \"type\": \"stdio\"}", "no path")] {
      ok(Core.parseManifest(json(bad), name: "h") == nil, "manifest with \(why): refused")
    }
    ok(Core.parseManifest(Data(repeating: 0x20, count: 64 * 1024 + 1), name: "h") == nil, "a manifest over 64 KiB: refused")
  }

  static func frame(_ n: UInt32, _ body: [UInt8]) -> Data {
    var d = Data(withUnsafeBytes(of: n.littleEndian) { Array($0) })
    d.append(contentsOf: body)
    return d
  }

  static func text(_ v: Any) -> String {
    (try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "?"
  }

  static func failure(_ r: (frames: [Any], error: Core.FrameError?)) -> Core.FrameError? { r.error }

  // R20.6: native message frames
  static func frames() {
    let a = Array("{\"a\":1}".utf8), b = Array("\"two\"".utf8)
    var d = Core.NativeFrames()
    let two = d.feed(frame(UInt32(a.count), a) + frame(UInt32(b.count), b))
    ok(two.error == nil && two.frames.map(text) == ["[{\"a\":1}]", "[\"two\"]"], "two frames in one read: \(two.frames.map(text))")
    ok(d.finish() == nil, "nothing left over")
    d = Core.NativeFrames()
    var got: [Any] = []
    for byte in frame(UInt32(a.count), a) { got += d.feed(Data([byte])).frames }
    ok(got.map(text) == ["[{\"a\":1}]"], "one frame across many reads")
    d = Core.NativeFrames()
    let goodBad = d.feed(frame(UInt32(a.count), a) + frame(1, Array("{".utf8)))
    ok(goodBad.frames.map(text) == ["[{\"a\":1}]"] && goodBad.error == .notJSON, "good then bad in one read: the good frame, then not JSON")
    d = Core.NativeFrames()
    let many = d.feed(Data((0..<5000).flatMap { _ in frame(UInt32(b.count), b) } + frame(UInt32(a.count), a).prefix(6)))
    ok(many.error == nil && many.frames.count == 5000, "5000 frames in one read: \(many.frames.count)")
    let rest = d.feed(frame(UInt32(a.count), a).dropFirst(6))
    ok(rest.frames.map(text) == ["[{\"a\":1}]"] && d.finish() == nil, "the frame cut at the end of a read completes in the next")
    for (n, why) in [(UInt32(1 << 20) + 1, "1 MiB + 1"), (UInt32.max, "0xFFFFFFFF")] {
      d = Core.NativeFrames()
      ok(failure(d.feed(frame(n, [0x7B]))) == .oversize, "length \(why): oversize")
    }
    d = Core.NativeFrames()
    ok(failure(d.feed(frame(UInt32(1 << 20), []))) == nil, "length 1 MiB exactly: waits for the body")
    for (body, why) in [(Array("{".utf8), "{"), ([UInt8(0xFF)], "byte 0xFF"), ([UInt8](), "zero length")] {
      d = Core.NativeFrames()
      ok(failure(d.feed(frame(UInt32(body.count), body))) == .notJSON, "body \(why): not JSON")
    }
    d = Core.NativeFrames()
    _ = d.feed(Data([3, 0]))
    ok(d.finish() == .truncated, "EOF inside the header: truncated")
    d = Core.NativeFrames()
    _ = d.feed(frame(10, Array("{\"a\"".utf8)))
    ok(d.finish() == .truncated, "EOF inside the body: truncated")
    d = Core.NativeFrames()
    _ = d.feed(frame(1, [0xFF]))
    ok(failure(d.feed(frame(UInt32(a.count), a))) == .dead, "a decoder stays dead after a bad frame")
    ok(Core.nativeFrame("hi") == frame(4, Array("\"hi\"".utf8)), "a string message framed")
    ok(Core.nativeFrame(["k": [1, NSNull()]]) == frame(14, Array("{\"k\":[1,null]}".utf8)), "an object framed")
    ok(Core.nativeFrame(Date()) == nil, "an unencodable message refused")
    ok(Core.nativeFrame(Double.nan) == nil, "NaN refused")
    ok(Core.nativeFrame(String(repeating: "x", count: 100), limit: 50) == nil, "a message over the limit refused")
  }

  static func agents() {
    for t in ["t3br", "t2cr", "a_b-C9", String(repeating: "x", count: 64)] { ok(Core.validTerminalID(t), "terminal id \(t)") }
    for t in ["", "--help", "../t1", "t1 t2", String(repeating: "x", count: 65), "m/t1", "t1\n", "é", "t1;x"] {
      ok(!Core.validTerminalID(t), "hostile terminal id \(t.debugDescription) refused")
    }
    ok(Core.spaceKey("sp1") == "sp1" && Core.spaceKey("mac/sp1") == "mac@sp1", "space keys as the mod makes them")
    for s in ["a@b", "..", "a/../b", String(repeating: "a", count: 65), "", "a/b/c", "-x", "/sp1"] {
      ok(Core.spaceKey(s) == nil, "hostile space id \(s.debugDescription) has no key")
    }
    let ls = json("""
    {"spaces": [
      {"id": "spA", "machine": null, "tabs": [{"id": "tbA", "terminals": [{"terminal": "tA", "sub_agents": ["tSub"]}]}]},
      {"id": "spB", "machine": null, "tabs": [{"id": "tbB", "terminals": [{"terminal": "tB", "sub_agents": []}, {"terminal": "tTwo"}]}]},
      {"id": "spC", "tabs": [{"id": "tbC", "terminals": [{"terminal": "tTwo", "sub_agents": []}]}]},
      {"id": "m/spR", "machine": "m", "tabs": [{"id": "m/tbR", "terminals": [{"terminal": "tRemote", "sub_agents": ["tA"]}]}]}
    ]}
    """)
    ok(Core.spaceOf(ls: ls, id: "tA") == .space("spA"), "a terminal's space (a remote space listing it is ignored)")
    ok(Core.spaceOf(ls: ls, id: "tSub") == .space("spA"), "a sub-agent's space")
    ok(Core.spaceOf(ls: ls, id: "tB") == .space("spB"), "space B's terminal")
    ok(Core.spaceOf(ls: ls, id: "tRemote") == Core.SpaceOf.none, "a terminal in a remote space only: none")
    ok(Core.spaceOf(ls: ls, id: "tTwo") == .ambiguous, "a terminal listed in two spaces: ambiguous")
    ok(Core.spaceOf(ls: ls, id: "tNone") == Core.SpaceOf.none, "a terminal in no space: none")
    for bad in ["", "{not json", "[1]", "{\"spaces\": 3}"] { ok(Core.spaceOf(ls: json(bad), id: "tA") == nil, "ls output \(bad.debugDescription) refused") }
    ok(Core.spaceOf(ls: json("{\"spaces\": [{\"id\": 7, \"tabs\": []}, \"x\"]}"), id: "tA") == Core.SpaceOf.none, "malformed spaces skipped")

    for t in ["t1", "t0", "t123456"] { ok(Core.validTabID(t), "tab id \(t)") }
    for t in ["", "t", "t0x", "T1", "t1234567", "../t1", "t1/..", "--tab", " t1", "t-1"] { ok(!Core.validTabID(t), "hostile tab id \(t.debugDescription) refused") }
    for t in ["@1", "@300", "#f", "button.go", String(repeating: "a", count: 1024)] { ok(Core.validTarget(t), "target \(t.prefix(20))") }
    for t in ["", "@", "@0", "@-1", "@1x", "@01", "@ 1", String(repeating: "a", count: 1025)] { ok(!Core.validTarget(t), "hostile target \(t.prefix(20).debugDescription) refused") }

    func ask(_ s: String) -> Core.Ask? { if case .success(let a) = Core.parseAsk(json(s)) { return a }; return nil }
    func why(_ s: String) -> String? { if case .failure(let e) = Core.parseAsk(json(s)) { return e.why }; return nil }
    ok(ask("{\"op\": \"open\", \"url\": \"https://a.test\"}") == Core.Ask(op: .open, tab: nil, url: "https://a.test"), "an open ask")
    ok(ask("{\"op\": \"open\", \"url\": \"x\", \"tab\": \"t2\", \"extra\": [1]}")?.tab == "t2", "unknown fields ignored")
    ok(ask("{\"op\": \"type\", \"target\": \"@3\", \"text\": \"-5\"}") == Core.Ask(op: .type, tab: nil, target: "@3", text: "-5"), "a type ask")
    ok(ask("{\"op\": \"key\", \"key\": \"enter\"}")?.key == "enter", "a key ask")
    ok(ask("{\"op\": \"close\", \"tab\": \"t1\"}")?.op == .close, "a close ask")
    let limit = String(repeating: "x", count: Core.textLimit)
    ok(ask("{\"op\": \"type\", \"target\": \"#f\", \"text\": \"\(limit)\"}") != nil, "text of exactly 32 KiB")
    let hostile = [
      "", "[]", "\"open\"", "{}", "{\"op\": \"OPEN\", \"url\": \"x\"}", "{\"op\": \"eval\", \"js\": \"1\"}", "{\"op\": \"opne\"}",
      "{\"op\": \"open\"}", "{\"op\": \"open\", \"url\": 7}", "{\"op\": \"read\", \"tab\": \"T1\"}", "{\"op\": \"read\", \"tab\": 1}",
      "{\"op\": \"read\", \"tab\": \"../t1\"}", "{\"op\": \"click\"}", "{\"op\": \"click\", \"target\": \"@0\"}",
      "{\"op\": \"click\", \"target\": \"\(String(repeating: "a", count: 1025))\"}", "{\"op\": \"type\", \"target\": \"@1\"}",
      "{\"op\": \"type\", \"target\": \"@1\", \"text\": \"\(limit)x\"}", "{\"op\": \"key\", \"key\": \"Enter\"}",
      "{\"op\": \"key\", \"key\": \"f1\"}", "{\"op\": \"show\"}", "{\"op\": \"close\", \"tab\": \"\"}",
    ]
    for h in hostile { ok(why(h) != nil, "hostile ask \(h.prefix(50).debugDescription) refused") }
    ok(Core.agentStatus(Core.Ask(op: .key, key: "tab")) == "Agent: pressed tab", "status after a key")
    ok(Core.agentStatus(Core.Ask(op: .tabs)) == nil, "listing tabs changes no status")
  }

  static func sessionCookies() {
    ok(Core.sessionCookies(json("not json")) == nil, "session cookies: bad JSON refused")
    ok(Core.sessionCookies(json("{\"a\": 1}")) == nil, "session cookies: an object refused")
    ok(Core.sessionCookies(json("[]")) == [], "session cookies: an empty array")
    let file = """
    [{"name": "s1", "value": "v", "domain": "127.0.0.1", "path": "/p", "secure": true, "httpOnly": true, "sameSite": "lax"},
     {"name": "s2", "value": "v", "domain": ".example.test", "sameSite": "none"},
     {"name": "e", "value": "v", "domain": "example.test", "expires": 1900000000},
     {"name": "a=b", "value": "v", "domain": "example.test"},
     {"name": "n", "value": "v", "domain": ""}, 7, "x"]
    """
    let got = Core.sessionCookies(json(file)) ?? []
    ok(got.map { $0.name } == ["s1", "s2"], "session cookies: an expiry, a bad name, no domain and non-objects skipped: \(got.map { $0.name })")
    ok(got.first == Core.CookieSpec(name: "s1", value: "v", domain: "127.0.0.1", path: "/p", secure: true, httpOnly: true, expires: nil, sameSite: "lax"),
       "session cookies: every field kept")
    ok(got.last?.sameSite == nil, "session cookies: an unknown SameSite is dropped")
    ok(Core.sessionCookies(Core.sessionCookiesData(got)) == got, "session cookies: written and read back unchanged")
  }

  static func privateFiles() {
    let dir = NSTemporaryDirectory() + "coretests-\(getpid())"
    mkdir(dir, 0o700)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    func put(_ name: String, _ body: String, mode: mode_t) -> String {
      let p = dir + "/" + name
      FileManager.default.createFile(atPath: p, contents: Data(body.utf8))
      chmod(p, mode)
      return p
    }
    let good = put("good", "[1]", mode: 0o600)
    ok(Folder.takePrivate(good, limit: 64) == Data("[1]".utf8), "private file: a 0600 file of ours is read")
    ok(access(good, F_OK) != 0, "private file: and deleted")
    for (name, mode) in [("g644", 0o644), ("g640", 0o640), ("g700", 0o700), ("g400", 0o400)] as [(String, mode_t)] {
      let p = put(name, "[1]", mode: mode)
      ok(Folder.takePrivate(p, limit: 64) == nil && access(p, F_OK) != 0, "private file: mode \(String(mode, radix: 8)) refused and deleted")
    }
    let big = put("big", String(repeating: "x", count: 65), mode: 0o600)
    ok(Folder.takePrivate(big, limit: 64) == nil && access(big, F_OK) != 0, "private file: over the limit refused and deleted")
    let target = put("target", "[1]", mode: 0o600)
    symlink(target, dir + "/link")
    ok(Folder.takePrivate(dir + "/link", limit: 64) == nil, "private file: a symlink refused")
    var st = stat()
    ok(lstat(dir + "/link", &st) != 0 && access(target, F_OK) == 0, "private file: the symlink deleted, its target kept")
    mkfifo(dir + "/fifo", 0o600)
    ok(Folder.takePrivate(dir + "/fifo", limit: 64) == nil && lstat(dir + "/fifo", &st) != 0, "private file: a FIFO refused and deleted")
    mkdir(dir + "/folder", 0o700)
    ok(Folder.takePrivate(dir + "/folder", limit: 64) == nil && access(dir + "/folder", F_OK) == 0, "private file: a folder refused, left")
    ok(Folder.takePrivate(dir + "/missing", limit: 64) == nil, "private file: missing")
    let shared = put("shared", "x", mode: 0o644)
    ok(Folder.readSmall(shared, limit: 64)?.0 == Data("x".utf8), "small file: any mode by default")
    ok(Folder.readSmall(shared, limit: 64, mode: 0o600) == nil && access(shared, F_OK) == 0, "small file: a wrong mode refused, left")
    chmod(shared, 0o600)
    ok(Folder.readSmall(shared, limit: 64, mode: 0o600)?.0 == Data("x".utf8), "small file: the asked mode read")
  }

  static func stores() {
    let dir = NSTemporaryDirectory() + "coretests-stores-\(getpid())"
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let a = Core.storeUUID(key: "a"), b = Core.storeUUID(key: "b"), c = Core.storeUUID(key: "c")
    ok(Folder.largestStore(in: dir) == nil, "stores: no folder")
    func fill(_ name: String, _ n: Int) {
      let p = dir + "/" + name + "/sub"
      try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
      FileManager.default.createFile(atPath: p + "/f", contents: Data(count: n))
    }
    try? FileManager.default.createDirectory(atPath: dir + "/" + c.uuidString.lowercased(), withIntermediateDirectories: true)
    ok(Folder.largestStore(in: dir) == nil, "stores: an empty one is none")
    fill(a.uuidString.lowercased(), 10)
    fill(b.uuidString, 100)
    fill("not-a-uuid", 10000)
    let big = dir + "/big"
    FileManager.default.createFile(atPath: big, contents: Data(count: 50000))
    symlink(big, dir + "/" + c.uuidString.lowercased() + "/link")
    ok(Folder.largestStore(in: dir) == b, "stores: the folder with the most bytes, any case; a symlink counts nothing")
    symlink(dir + "/not-a-uuid", dir + "/" + Core.storeUUID(key: "d").uuidString.lowercased())
    ok(Folder.largestStore(in: dir) == b, "stores: a folder name not a UUID, or a symlinked folder, is not counted")
  }
}
