// Rules and private-file helpers shared by the helper and the browser-tab command: no AppKit or WebKit, so
// CoreTests.swift compiles with this file alone.
import CryptoKit
import Foundation

enum Core {
  // MARK: Space keys

  static func validKey(_ key: String) -> Bool {
    let parts = key.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2 else { return false }
    return parts.allSatisfy { validPart(String($0)) }
  }

  private static func validPart(_ p: String) -> Bool {
    let u = Array(p.utf8)
    guard (1...64).contains(u.count) else { return false }
    for (i, c) in u.enumerated() {
      let alnum = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
      if !(alnum || (i > 0 && c == 45)) { return false }
    }
    return true
  }

  // MARK: Store identifier

  /// The first 16 bytes of SHA-256("herdr-browser-tab:" + salt + key), as an RFC 9562 version 8 UUID.
  static func storeUUID(key: String, salt: String = "") -> UUID {
    var b = Array(SHA256.hash(data: Data(("herdr-browser-tab:" + salt + key).utf8)).prefix(16))
    b[6] = (b[6] & 0x0F) | 0x80
    b[8] = (b[8] & 0x3F) | 0x80
    return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
  }

  // MARK: Addresses

  enum Address: Equatable { case url(String), refused(String) }

  private static func badChar(_ s: String) -> Bool {
    s.unicodeScalars.contains { $0.value <= 0x20 || $0.value == 0x7F }
  }

  private static func hostOf(_ rest: Substring) -> Substring {
    if let i = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { return rest[..<i] }
    return rest
  }

  static func validHost(_ h: Substring) -> Bool {
    var name = h
    if let colon = h.lastIndex(of: ":"), !h.hasPrefix("[") || h[..<colon].hasSuffix("]") {
      let port = h[h.index(after: colon)...]
      guard (1...5).contains(port.count), port.allSatisfy({ $0.isASCII && $0.isNumber }),
            let p = Int(port), (1...65535).contains(p) else { return false }
      name = h[..<colon]
    }
    if name.hasPrefix("[") {
      guard name.hasSuffix("]"), name.count > 2 else { return false }
      return name.dropFirst().dropLast().allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") }
    }
    // Each "%41" escape counts as one letter; a "%" that starts no escape leaves WebKit with no URL.
    var units: [Character] = []
    var c = Array(name)[...]
    while let ch = c.first {
      if ch == "%" {
        guard c.count >= 3, c.dropFirst().prefix(2).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
        units.append("a")
        c = c.dropFirst(3)
      } else {
        units.append(ch)
        c = c.dropFirst()
      }
    }
    guard let f = units.first, let l = units.last else { return false }
    let edge: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "~") }
    guard edge(f), edge(l) else { return false }
    return units.allSatisfy { edge($0) || $0 == "." || $0 == "-" }
  }

  private static func isLocal(_ host: Substring) -> Bool {
    var name = host
    if let c = host.lastIndex(of: ":") { name = host[..<c] }
    let n = name.lowercased()
    return n == "localhost" || n == "127.0.0.1"
  }

  /// Address-bar text -> a URL to load, or why not.
  static func address(_ text: String) -> Address {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return .refused("Type a web address") }
    if badChar(t) { return .refused("A web address has no spaces or control characters") }
    if t.lowercased() == "about:blank" { return .url("about:blank") }
    let lower = t.lowercased()
    for scheme in ["http", "https"] where lower.hasPrefix(scheme + "://") {
      let rest = t.dropFirst(scheme.count + 3)
      guard validHost(hostOf(rest)) else { return .refused("That address has no host") }
      return loadable(scheme + "://" + rest)
    }
    let host = hostOf(Substring(t))
    guard validHost(host) else {
      if let c = t.firstIndex(of: ":"), let f = t.first, f.isASCII, f.isLetter,
         t[..<c].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }) {
        return .refused("\(t[..<c]): addresses are not opened here")
      }
      return .refused("Not a web address")
    }
    return loadable((isLocal(host) ? "http://" : "https://") + t)
  }

  private static func loadable(_ u: String) -> Address {
    URL(string: u) == nil ? .refused("That address can't be opened") : .url(u)
  }

  /// A page's own main-frame navigation: http, https and about:blank only.
  static func mainFrameAllowed(_ url: URL?) -> Bool {
    guard let u = url, let s = u.scheme?.lowercased() else { return false }
    if s == "http" || s == "https" { return u.host != nil && !(u.host ?? "").isEmpty }
    return s == "about" && u.absoluteString.lowercased() == "about:blank"
  }

  /// Subframes follow WebKit, except file:.
  static func subframeAllowed(_ url: URL?) -> Bool {
    url?.scheme?.lowercased() != "file"
  }

  // MARK: Hook output

  struct CookieSpec: Equatable {
    var name: String, value: String, domain: String, path: String
    var secure: Bool, httpOnly: Bool, expires: Double?
    var sameSite: String? = nil
  }

  struct HookResult: Equatable {
    var cookies: [CookieSpec] = []
    var watch: [String] = []
    var negotiate: [NegotiatePattern] = []
    var extensions: [String] = []
    var nativeHosts: [String: String] = [:]
  }

  enum HookError: Error, Equatable { case notJSON, notObject }

  static func cookie(_ o: Any) -> CookieSpec? {
    guard let d = o as? [String: Any] else { return nil }
    guard let name = d["name"] as? String, let value = d["value"] as? String, let domain = d["domain"] as? String else { return nil }
    if name.isEmpty || domain.isEmpty { return nil }
    if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0 == ";" || $0 == "=" || $0 == " " }) { return nil }
    if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0 == ";" }) { return nil }
    if domain.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F || $0 == ";" }) { return nil }
    var path = "/"
    if let p = d["path"] { guard let ps = p as? String, !ps.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == ";" }) else { return nil }; if !ps.isEmpty { path = ps } }
    func flag(_ k: String) -> Bool?? {
      guard let v = d[k] else { return .some(nil) }
      guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
      return .some(n.boolValue)
    }
    guard let secure = flag("secure"), let httpOnly = flag("httpOnly") else { return nil }
    var expires: Double?
    if let e = d["expires"] {
      guard let n = e as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
      expires = n.doubleValue
    }
    return CookieSpec(name: name, value: value, domain: domain, path: path, secure: secure ?? false, httpOnly: httpOnly ?? false, expires: expires)
  }

  static func parseHook(_ data: Data) -> Result<HookResult, HookError> {
    guard let o = JSON.parse(data) else { return .failure(.notJSON) }
    guard let d = o as? [String: Any] else { return .failure(.notObject) }
    var r = HookResult()
    for c in (d["cookies"] as? [Any] ?? []).prefix(500) { if let s = cookie(c) { r.cookies.append(s) } }
    for w in (d["watch"] as? [Any] ?? []) {
      if r.watch.count >= 16 { break }
      if let p = w as? String, p.hasPrefix("/"), !badChar(p) { r.watch.append(p) }
    }
    for n in (d["negotiateHosts"] as? [Any] ?? []) { if let s = n as? String, let p = NegotiatePattern(s) { r.negotiate.append(p) } }
    r.extensions = Array((d["extensions"] as? [Any] ?? []).compactMap { $0 as? String }.filter(cleanPath).prefix(8))
    let hosts = (d["nativeHosts"] as? [String: Any] ?? [:]).compactMap { k, v -> (String, String)? in
      guard validHostName(k), let p = v as? String, cleanPath(p) else { return nil }
      return (k, p)
    }
    r.nativeHosts = Dictionary(uniqueKeysWithValues: hosts.sorted { $0.0 < $1.0 }.prefix(8).map { $0 })
    return .success(r)
  }

  // MARK: Session cookies

  /// The session-cookies file -> its cookies; nil when it is not a JSON array. Entries the hook's rules refuse, and
  /// entries with an expiry, are skipped.
  static func sessionCookies(_ data: Data) -> [CookieSpec]? {
    guard let a = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
    return a.compactMap { o in
      guard var c = cookie(o), c.expires == nil else { return nil }
      let s = (o as? [String: Any])?["sameSite"] as? String
      c.sameSite = s == "lax" || s == "strict" ? s : nil
      return c
    }
  }

  static func sessionCookiesData(_ cs: [CookieSpec]) -> Data {
    let a: [[String: Any]] = cs.map { c in
      var o: [String: Any] = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path, "secure": c.secure, "httpOnly": c.httpOnly]
      if let s = c.sameSite { o["sameSite"] = s }
      return o
    }
    return (try? JSONSerialization.data(withJSONObject: a, options: [.sortedKeys])) ?? Data("[]".utf8)
  }

  // MARK: Extensions and native hosts

  /// Absolute, at most 1024 bytes, no control character (C0, DEL, C1), no empty, "." or ".." component.
  static func cleanPath(_ s: String) -> Bool {
    guard s.hasPrefix("/"), s.utf8.count <= 1024, !s.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }) else { return false }
    return s.split(separator: "/", omittingEmptySubsequences: false).dropFirst().allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  static func validHostName(_ s: String) -> Bool {
    s.utf8.count <= 128 && s.range(of: "^[a-z0-9_]+(\\.[a-z0-9_]+)*$", options: .regularExpression) != nil
  }

  /// Owned by the person or root, and not writable by group or others.
  static func trustedOwner(uid: UInt32, mode: UInt16, me: UInt32) -> Bool {
    (uid == me || uid == 0) && mode & 0o022 == 0
  }

  /// A native host manifest -> its program's path, if it names `name`, is stdio and has a clean path.
  static func parseManifest(_ data: Data, name: String) -> String? {
    guard data.count <= 64 * 1024, let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          d["name"] as? String == name, d["type"] as? String == "stdio", let p = d["path"] as? String, cleanPath(p) else { return nil }
    return p
  }

  enum FrameError: Error, Equatable { case oversize, notJSON, truncated, dead }

  /// Chrome's native messaging frames from a host: a 4-byte little-endian length, then that many bytes of JSON.
  struct NativeFrames {
    static let limit = 1 << 20
    private var buf = Data()
    private var dead = false

    /// The whole frames in `d` (with what came before), in order, up to the first bad one, which is `error`.
    mutating func feed(_ d: Data) -> (frames: [Any], error: FrameError?) {
      guard !dead else { return ([], .dead) }
      buf.append(d)
      var out: [Any] = []
      var at = buf.startIndex
      defer { buf = Data(buf[at...]) }
      while buf.endIndex - at >= 4 {
        let n = buf[at ..< at + 4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard n <= NativeFrames.limit else { dead = true; return (out, .oversize) }
        guard buf.endIndex - at >= 4 + n else { break }
        let body = buf.subdata(in: at + 4 ..< at + 4 + n)
        at += 4 + n
        guard let v = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else { dead = true; return (out, .notJSON) }
        out.append(v)
      }
      return (out, nil)
    }

    /// At the host's EOF: bytes left over are a cut-short frame.
    func finish() -> FrameError? { buf.isEmpty || dead ? nil : .truncated }
  }

  /// A message for a host, framed; nil if it is not JSON or is over `limit` bytes.
  static func nativeFrame(_ v: Any, limit: Int = 64 << 20) -> Data? {
    // isValidJSONObject takes only a container, so the value is wrapped and the brackets dropped.
    guard JSONSerialization.isValidJSONObject([v]), let d = try? JSONSerialization.data(withJSONObject: [v]) else { return nil }
    let body = d.dropFirst().dropLast()
    guard body.count <= limit else { return nil }
    var n = UInt32(body.count).littleEndian
    return Data(bytes: &n, count: 4) + body
  }

  /// `https://host` (that host) or `https://.domain` (the domain and its subdomains).
  struct NegotiatePattern: Equatable {
    let host: String
    let subdomains: Bool
    init?(_ s: String) {
      guard s.lowercased().hasPrefix("https://") else { return nil }
      var h = s.dropFirst(8).lowercased()
      var sub = false
      if h.hasPrefix(".") { sub = true; h.removeFirst() }
      guard !h.isEmpty, h.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }),
            !h.hasPrefix("."), !h.hasSuffix("."), !h.contains("..") else { return nil }
      host = h
      subdomains = sub
    }
    func matches(_ host: String) -> Bool {
      let h = host.lowercased()
      return h == self.host || (subdomains && h.hasSuffix("." + self.host))
    }
  }

  enum NegotiateAnswer: Equatable { case performDefault, reject }

  static func negotiate(scheme: String?, host: String, patterns: [NegotiatePattern]) -> NegotiateAnswer {
    guard scheme?.lowercased() == "https" else { return .reject }
    return patterns.contains { $0.matches(host) } ? .performDefault : .reject
  }

  // MARK: Input files

  static func validInputName(_ n: String) -> Bool {
    let u = Array(n.utf8)
    guard u.count == 21, n.hasSuffix(".json") else { return false }
    return u.prefix(16).allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) }
  }

  struct Rect: Equatable { var x, y, w, h: Double }

  static func rect(_ o: Any?) -> Rect? {
    guard let d = o as? [String: Any] else { return nil }
    func n(_ k: String) -> Double? {
      guard let v = d[k] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID() else { return nil }
      let x = v.doubleValue
      return x.isFinite ? x : nil
    }
    guard let x = n("x"), let y = n("y"), let w = n("w"), let h = n("h"),
          abs(x) <= 100000, abs(y) <= 100000, (1...20000).contains(w), (1...20000).contains(h) else { return nil }
    return Rect(x: x, y: y, w: w, h: h)
  }

  struct Binding: Equatable { let chord: Chord; let action: String }

  enum Command: Equatable {
    case nav(String), back, forward, reload, stop, newTab, closeTab(String), showTab(String)
    // Test switch only: run script in the shown page, press a chord in the page, give the page the keyboard, hide
    // the helper app.
    case eval(String), testKey(String), focusPage, testHideApp, terminate
  }

  struct Input: Equatable {
    var key: String
    var shown = false, visible = false, focus = false, stale = false, closed = false
    var window: Rect?
    var page: Rect?
    var bindings: [Binding] = []
    var cmds: [(n: Int, cmd: Command)] = []
    static func == (a: Input, b: Input) -> Bool {
      a.key == b.key && a.shown == b.shown && a.visible == b.visible && a.focus == b.focus && a.stale == b.stale
        && a.closed == b.closed && a.window == b.window && a.page == b.page && a.bindings == b.bindings
        && a.cmds.map { $0.n } == b.cmds.map { $0.n }
    }
    /// Geometry present and valid.
    var placeable: Bool { window != nil && page != nil }
  }

  static func isAction(_ a: String) -> Bool {
    a.range(of: "^[a-z0-9_-]+(\\.[a-z0-9_-]+)+(:[A-Za-z0-9_-]+)?$", options: .regularExpression) != nil
  }

  /// Parses one mod input file. `allowEval` is the test switch only.
  static func parseInput(_ data: Data, allowEval: Bool = false) -> Input? {
    guard data.count <= 256 * 1024,
          let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          (d["v"] as? NSNumber)?.intValue == 1,
          let key = d["key"] as? String, validKey(key) else { return nil }
    var i = Input(key: key)
    func b(_ k: String) -> Bool { (d[k] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false }
    i.shown = b("shown"); i.visible = b("visible"); i.focus = b("focus"); i.stale = b("stale"); i.closed = b("closed")
    i.window = rect(d["window"])
    i.page = rect(d["page"])
    for k in (d["keys"] as? [Any] ?? []) {
      if i.bindings.count >= 500 { break }
      guard let o = k as? [String: Any], let keys = o["keys"] as? String, let action = o["action"] as? String,
            keys.count <= 64, isAction(action), let c = Chord(keys) else { continue }
      i.bindings.append(Binding(chord: c, action: action))
    }
    for c in (d["cmds"] as? [Any] ?? []).suffix(50) {
      guard let o = c as? [String: Any], let n = (o["n"] as? NSNumber)?.intValue, let t = o["t"] as? String else { continue }
      let cmd: Command?
      switch t {
      case "nav": cmd = (o["url"] as? String).map { .nav($0) }
      case "back": cmd = .back
      case "forward": cmd = .forward
      case "reload": cmd = .reload
      case "stop": cmd = .stop
      case "newTab": cmd = .newTab
      case "closeTab": cmd = (o["id"] as? String).map { .closeTab($0) }
      case "showTab": cmd = (o["id"] as? String).map { .showTab($0) }
      case "eval": cmd = allowEval ? (o["js"] as? String).map { .eval($0) } : nil
      case "key": cmd = allowEval ? (o["chord"] as? String).map { .testKey($0) } : nil
      case "focusPage": cmd = allowEval ? .focusPage : nil
      case "hideApp": cmd = allowEval ? .testHideApp : nil
      case "terminate": cmd = allowEval ? .terminate : nil
      default: cmd = nil
      }
      if let cmd = cmd { i.cmds.append((n, cmd)) }
    }
    return i
  }

  // MARK: Chords

  struct Chord: Equatable, Hashable {
    var cmd = false, ctrl = false, alt = false, shift = false
    var key: String
    init?(_ s: String) {
      var rest = Substring(s.lowercased())
      var c = false, k = false, a = false, sh = false
      while true {
        var hit = false
        for (m, set) in [("cmd-", 0), ("ctrl-", 1), ("alt-", 2), ("shift-", 3)] where rest.hasPrefix(m) && rest.count > m.count {
          rest = rest.dropFirst(m.count); hit = true
          switch set { case 0: c = true; case 1: k = true; case 2: a = true; default: sh = true }
        }
        if !hit { break }
      }
      guard !rest.isEmpty, !rest.contains(" ") else { return nil }
      cmd = c; ctrl = k; alt = a; shift = sh; key = String(rest)
    }
    init(cmd: Bool, ctrl: Bool, alt: Bool, shift: Bool, key: String) {
      self.cmd = cmd; self.ctrl = ctrl; self.alt = alt; self.shift = shift; self.key = key
    }
  }

  static let namedKeys: [UInt16: String] = [
    123: "left", 124: "right", 125: "down", 126: "up", 48: "tab", 36: "enter", 76: "enter", 53: "escape",
    49: "space", 51: "backspace", 117: "delete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
    122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10",
    103: "f11", 111: "f12",
  ]

  /// A key press -> the chords it can mean: its unshifted character with every modifier, and for a shifted
  /// press also the shifted character without shift ("cmd-+").
  static func chords(keyCode: UInt16, unshifted: String, shifted: String, cmd: Bool, ctrl: Bool, alt: Bool, shift: Bool) -> [Chord] {
    if let n = namedKeys[keyCode] { return [Chord(cmd: cmd, ctrl: ctrl, alt: alt, shift: shift, key: n)] }
    var out = [Chord(cmd: cmd, ctrl: ctrl, alt: alt, shift: shift, key: unshifted.lowercased())]
    if shift, !shifted.isEmpty, shifted != unshifted { out.append(Chord(cmd: cmd, ctrl: ctrl, alt: alt, shift: false, key: shifted.lowercased())) }
    return out
  }

  // MARK: Placement

  /// The mod's report (screen points, top-left origin) -> an AppKit frame (bottom-left origin of the primary screen).
  static func panelFrame(window: Rect, page: Rect, primaryHeight: Double) -> Rect {
    let x = window.x + page.x, top = window.y + page.y
    return Rect(x: x, y: primaryHeight - (top + page.h), w: page.w, h: page.h)
  }

  /// The CG window (top-left) closest to the reported frame, and whether it equals it within half a point.
  static func windowMatches(reported: Rect, candidates: [Rect]) -> Bool {
    guard let best = candidates.min(by: { dist($0, reported) < dist($1, reported) }) else { return false }
    return dist(best, reported) <= 0.5
  }

  private static func dist(_ a: Rect, _ b: Rect) -> Double {
    max(abs(a.x - b.x), abs(a.y - b.y), abs(a.w - b.w), abs(a.h - b.h))
  }

  struct ShowFacts { var herdrOrHelperFront: Bool; var panelKey: Bool; var windowMatches: Bool }

  /// R7: whether a copy's page may show.
  static func mayShow(_ i: Input, _ f: ShowFacts) -> Bool {
    i.shown && i.visible && !i.closed && f.herdrOrHelperFront && (i.focus || f.panelKey) && i.placeable && !i.stale && f.windowMatches
  }

  // MARK: Crashed pages

  /// A page's content process crashed at `now`: reload it unless it already crashed 3 times in the last minute.
  static func crashReload(_ times: [Double], now: Double) -> (times: [Double], reload: Bool) {
    let recent = times.filter { now - $0 < 60 }
    return recent.count < 3 ? (recent + [now], true) : (recent, false)
  }

  // MARK: Saved tabs and log text

  /// A URL as the log may show it: scheme, host and path, never the query or fragment.
  static func logURL(_ u: URL?) -> String {
    guard let u = u else { return "-" }
    var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
    c?.query = nil; c?.fragment = nil; c?.user = nil; c?.password = nil
    return c?.string ?? "-"
  }

  // MARK: Agents

  static func validTerminalID(_ s: String) -> Bool {
    s.range(of: "^[A-Za-z0-9_][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil
  }

  /// A space id from Herdr -> its folder key, as the mod's spaceKey(): "<machine>/<id>" becomes "<machine>@<id>".
  static func spaceKey(_ id: String) -> String? {
    guard !id.contains("@") else { return nil }
    let parts = id.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count <= 2 else { return nil }
    let key = parts.joined(separator: "@")
    return validKey(key) ? key : nil
  }

  enum SpaceOf: Equatable { case space(String), none, ambiguous }

  /// `herdr-app ls` output -> the local space listing `id` as a terminal or a sub-agent; nil when not that JSON.
  static func spaceOf(ls: Data, id: String) -> SpaceOf? {
    guard let d = (try? JSONSerialization.jsonObject(with: ls)) as? [String: Any], let spaces = d["spaces"] as? [Any] else { return nil }
    var found = Set<String>()
    for case let s as [String: Any] in spaces {
      guard let sid = s["id"] as? String, s["machine"] == nil || s["machine"] is NSNull else { continue }
      for case let t as [String: Any] in s["tabs"] as? [Any] ?? [] {
        for case let term as [String: Any] in t["terminals"] as? [Any] ?? [] {
          if term["terminal"] as? String == id || (term["sub_agents"] as? [Any] ?? []).contains(where: { $0 as? String == id }) {
            found.insert(sid)
          }
        }
      }
    }
    if found.count > 1 { return .ambiguous }
    return found.first.map { .space($0) } ?? SpaceOf.none
  }

  static func validTabID(_ s: String) -> Bool {
    s.range(of: "^t[0-9]{1,6}$", options: .regularExpression) != nil
  }

  /// `@<n>` from the latest read, or a CSS selector of at most 1024 characters.
  static func validTarget(_ s: String) -> Bool {
    if s.hasPrefix("@") { return s.range(of: "^@[1-9][0-9]{0,5}$", options: .regularExpression) != nil }
    return !s.isEmpty && s.count <= 1024
  }

  static let agentKeys: Set<String> = ["enter", "escape", "tab", "up", "down", "left", "right"]
  static let textLimit = 32 * 1024

  struct Ask: Equatable {
    enum Op: String { case open, read, click, type, key, tabs, show, close, shot }
    var op: Op
    var tab: String?
    var url = "", target = "", text = "", key = ""
  }

  /// One ask file -> what to do, or why not. Each field is typed and limited; unknown fields are ignored.
  static func parseAsk(_ data: Data) -> Result<Ask, AskError> {
    guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .failure(AskError("Not a request")) }
    guard let o = d["op"] as? String, let op = Ask.Op(rawValue: o) else { return .failure(AskError("Unknown request")) }
    var a = Ask(op: op)
    if let t = d["tab"] {
      guard let s = t as? String, validTabID(s) else { return .failure(AskError("Not a page tab id")) }
      a.tab = s
    }
    func str(_ k: String) -> String? { d[k] as? String }
    switch op {
    case .open:
      guard let u = str("url") else { return .failure(AskError("No address")) }
      a.url = u
    case .click, .type:
      guard let t = str("target"), validTarget(t) else { return .failure(AskError("Not a ref (@<n>) or a selector of at most 1024 characters")) }
      a.target = t
      if op == .type {
        guard let x = str("text"), x.utf8.count <= textLimit else { return .failure(AskError("Text of at most 32 KiB")) }
        a.text = x
      }
    case .key:
      guard let k = str("key"), agentKeys.contains(k) else { return .failure(AskError("Not a key: enter, escape, tab, up, down, left or right")) }
      a.key = k
    case .show, .close:
      guard a.tab != nil else { return .failure(AskError("No page tab id")) }
    case .read, .tabs, .shot: break
    }
    return .success(a)
  }

  struct AskError: Error, Equatable {
    let why: String
    init(_ w: String) { why = w }
  }

  /// The space's status line after an agent's ask, or nil for asks that change nothing on screen.
  static func agentStatus(_ a: Ask) -> String? {
    switch a.op {
    case .open: return "Agent: opened a page"
    case .read: return "Agent: read the page"
    case .click: return "Agent: clicked"
    case .type: return "Agent: typed"
    case .key: return "Agent: pressed \(a.key)"
    case .shot: return "Agent: took a screenshot"
    case .tabs, .show, .close: return nil
    }
  }
}

// MARK: Private folders and files

enum Folder {
  /// Makes `path` a 0700 folder owned by us. Refuses a symlink, a non-folder or someone else's.
  static func ensure(_ path: String) -> Bool {
    mkdir(path, 0o700)
    var st = stat()
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return false }
    if st.st_mode & 0o777 != 0o700 { chmod(path, 0o700) }
    return true
  }

  static func writeAtomic(_ path: String, _ data: Data, tmp given: String? = nil) -> Bool {
    let tmp = given ?? path + ".tmp.\(getpid())"
    unlink(tmp)
    let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return false }
    let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
    close(fd)
    guard ok, rename(tmp, path) == 0 else { unlink(tmp); return false }
    return true
  }

  /// A regular file of ours of at most `limit` bytes (and of `mode`, when given), opened without following a symlink
  /// and without blocking on a FIFO.
  static func readSmall(_ path: String, limit: Int, mode: mode_t? = nil) -> (Data, Double)? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), Int(st.st_size) <= limit,
          mode.map({ st.st_mode & 0o7777 == $0 }) ?? true else { return nil }
    var buf = [UInt8](repeating: 0, count: Int(st.st_size) + 1)
    let n = read(fd, &buf, buf.count)
    guard n >= 0, n <= limit else { return nil }
    return (Data(buf[0..<n]), mtime(st))
  }

  /// The file's bytes when it is a regular file of ours, mode 0600 and at most `limit` bytes. The name is unlinked
  /// whatever it is (a symlink itself, never its target), so a file is used at most once.
  static func takePrivate(_ path: String, limit: Int) -> Data? {
    defer { unlink(path) }
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o7777 == 0o600,
          Int(st.st_size) <= limit else { return nil }
    var buf = [UInt8](repeating: 0, count: Int(st.st_size) + 1)
    let n = read(fd, &buf, buf.count)
    guard n >= 0, n <= limit else { return nil }
    return Data(buf[0..<n])
  }

  /// Of the folders in `dir` named by a UUID (any case), the one holding the most bytes in regular files; nil when
  /// none holds any. Symlinks are never followed.
  static func largestStore(in dir: String) -> UUID? {
    var best: (id: UUID, bytes: Int64)?
    for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
      guard let u = UUID(uuidString: name) else { continue }
      let root = dir + "/" + name
      var st = stat()
      guard lstat(root, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
      var total: Int64 = 0
      for case let rel as String in FileManager.default.enumerator(atPath: root) ?? NSEnumerator() {
        if lstat(root + "/" + rel, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { total += Int64(st.st_size) }
      }
      if total > 0, total > best?.bytes ?? 0 { best = (u, total) }
    }
    return best?.id
  }

  static func mtime(_ st: stat) -> Double {
    Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
  }
}

/// A small JSON reader for hook output: unlike JSONSerialization it reads an out-of-range number (1e309) as
/// infinity, so one bad cookie is skipped instead of failing the whole output.
enum JSON {
  static func parse(_ data: Data) -> Any? {
    var p = Parser(Array(data))
    p.space()
    guard let v = p.value(depth: 0) else { return nil }
    p.space()
    return p.i == p.b.count ? v : nil
  }

  struct Parser {
    let b: [UInt8]
    var i = 0
    init(_ b: [UInt8]) { self.b = b }

    mutating func space() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }

    mutating func lit(_ s: String) -> Bool {
      let u = Array(s.utf8)
      guard i + u.count <= b.count, Array(b[i..<i + u.count]) == u else { return false }
      i += u.count
      return true
    }

    mutating func value(depth: Int) -> Any? {
      guard depth < 64, i < b.count else { return nil }
      switch b[i] {
      case 0x7B: return object(depth: depth)
      case 0x5B: return array(depth: depth)
      case 0x22: return string()
      case 0x74: return lit("true") ? NSNumber(value: true) : nil
      case 0x66: return lit("false") ? NSNumber(value: false) : nil
      case 0x6E: return lit("null") ? NSNull() : nil
      default: return number()
      }
    }

    mutating func object(depth: Int) -> Any? {
      i += 1
      var d: [String: Any] = [:]
      space()
      if i < b.count, b[i] == 0x7D { i += 1; return d }
      while true {
        space()
        guard i < b.count, b[i] == 0x22, let k = string() else { return nil }
        space()
        guard i < b.count, b[i] == 0x3A else { return nil }
        i += 1; space()
        guard let v = value(depth: depth + 1) else { return nil }
        d[k] = v
        space()
        guard i < b.count else { return nil }
        if b[i] == 0x2C { i += 1; continue }
        if b[i] == 0x7D { i += 1; return d }
        return nil
      }
    }

    mutating func array(depth: Int) -> Any? {
      i += 1
      var a: [Any] = []
      space()
      if i < b.count, b[i] == 0x5D { i += 1; return a }
      while true {
        space()
        guard let v = value(depth: depth + 1) else { return nil }
        a.append(v)
        space()
        guard i < b.count else { return nil }
        if b[i] == 0x2C { i += 1; continue }
        if b[i] == 0x5D { i += 1; return a }
        return nil
      }
    }

    mutating func hex4() -> UInt32? {
      guard i + 4 <= b.count, let v = UInt32(String(decoding: b[i..<i + 4], as: UTF8.self), radix: 16) else { return nil }
      i += 4
      return v
    }

    mutating func string() -> String? {
      i += 1
      var out = [UInt8]()
      while i < b.count {
        let c = b[i]
        if c == 0x22 { i += 1; return String(bytes: out, encoding: .utf8) }
        if c < 0x20 { return nil }
        if c != 0x5C { out.append(c); i += 1; continue }
        i += 1
        guard i < b.count else { return nil }
        let e = b[i]; i += 1
        switch e {
        case 0x22, 0x5C, 0x2F: out.append(e)
        case 0x62: out.append(0x08)
        case 0x66: out.append(0x0C)
        case 0x6E: out.append(0x0A)
        case 0x72: out.append(0x0D)
        case 0x74: out.append(0x09)
        case 0x75:
          guard var cp = hex4() else { return nil }
          if (0xD800..<0xDC00).contains(cp) {
            guard lit("\\u"), let lo = hex4(), (0xDC00..<0xE000).contains(lo) else { return nil }
            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
          }
          guard let s = Unicode.Scalar(cp) else { return nil }
          out.append(contentsOf: Array(String(Character(s)).utf8))
        default: return nil
        }
      }
      return nil
    }

    mutating func number() -> Any? {
      let start = i
      if i < b.count, b[i] == 0x2D { i += 1 }
      while i < b.count, (0x30...0x39).contains(b[i]) || b[i] == 0x2E || b[i] == 0x65 || b[i] == 0x45 || b[i] == 0x2B || b[i] == 0x2D { i += 1 }
      let t = String(decoding: b[start..<i], as: UTF8.self)
      guard t.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", options: .regularExpression) != nil, let d = Double(t) else { return nil }
      return NSNumber(value: d)
    }
  }
}
