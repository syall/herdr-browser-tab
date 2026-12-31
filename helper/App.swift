// HerdrBrowserTab.app: real web pages for Herdr's Browser tabs. One process for every space; it reads the mod
// copies' input files in <state>/run/in and writes each space's <state>/spaces/<key>/state.json. It opens no socket.
import AppKit
import Darwin
import WebKit

// MARK: Settings

struct Env {
  static let e = ProcessInfo.processInfo.environment
  /// Tests point the state folder, the hook and the store identifier's salt at one temp folder.
  static let testHome = e["HERDR_BROWSER_TAB_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
  /// The test switch: eval/key/focusPage/hideApp commands, automatic answers to dialogs and panels, no front-app or
  /// window-frame checks. Off unless this variable is exactly "1".
  static let test = e["HERDR_BROWSER_TAB_TEST"] == "1"
  /// The same home the mod's home() names: $HOME when it is absolute.
  static let home = e["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()
  static let state = testHome.map { $0 + "/state" } ?? home + "/.local/state/herdr-browser-tab"
  static let hook = testHome.map { $0 + "/sign-in" } ?? home + "/.config/herdr-browser-tab/sign-in"
  static let salt = testHome ?? ""
  static let idle: Double = test ? (e["HERDR_BROWSER_TAB_IDLE"].flatMap(Double.init) ?? 60) : 60
  static let herdrID = test ? (e["HERDR_BROWSER_TAB_HERDR_ID"] ?? "dev.herdr.app") : "dev.herdr.app"
  static let watchEvery: Double = test ? (e["HERDR_BROWSER_TAB_WATCH_EVERY"].flatMap(Double.init) ?? 30) : 30
  /// How long a one-shot native message waits for its reply.
  static let nativeWait: Double = test ? (e["HERDR_BROWSER_TAB_NATIVE_WAIT"].flatMap(Double.init) ?? 30) : 30
}

let uid = getuid()

// MARK: Log (names events and errors; never query strings, cookie names or values)

enum Log {
  static func line(_ s: String) {
    let path = Env.state + "/helper.log"
    var st = stat()
    if lstat(path, &st) == 0, st.st_size > 1 << 20 { rename(path, path + ".1") }
    let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return }
    let t = ISO8601DateFormatter().string(from: Date())
    let d = Array("\(t) \(s)\n".utf8)
    _ = d.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    close(fd)
  }
}

/// Spawn attributes for a hook or host: its own process group, no inherited descriptors, and SIGTERM and SIGPIPE at
/// their defaults (the helper ignores both, and a child would inherit that).
func childAttr(_ attr: inout posix_spawnattr_t?) {
  posix_spawnattr_init(&attr)
  posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
  posix_spawnattr_setpgroup(&attr, 0)
  var sigs = sigset_t()
  sigemptyset(&sigs)
  sigaddset(&sigs, SIGTERM)
  sigaddset(&sigs, SIGPIPE)
  posix_spawnattr_setsigdefault(&attr, &sigs)
}

// MARK: The sign-in hook

enum Hook {
  enum Outcome { case none, failed, ok(Core.HookResult) }

  /// Runs the hook with one argument, no shell, a 10 s limit (then its process group is killed), at most 1 MiB of
  /// stdout and stderr discarded. Call off the main thread.
  static func run(folder: String) -> Outcome {
    var st = stat()
    guard stat(Env.hook, &st) == 0 else { return .none }
    guard (st.st_mode & S_IFMT) == S_IFREG, access(Env.hook, X_OK) == 0 else { return .failed }
    var pipeFDs: [Int32] = [0, 0]
    guard pipe(&pipeFDs) == 0 else { return .failed }
    var fa: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fa)
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&fa, pipeFDs[1], 1)
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addclose(&fa, pipeFDs[0])
    posix_spawn_file_actions_addclose(&fa, pipeFDs[1])
    var attr: posix_spawnattr_t?
    childAttr(&attr)
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(Env.hook), strdup(folder), nil]
    let rc = posix_spawn(&pid, Env.hook, &fa, &attr, argv, environ)
    argv.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
    close(pipeFDs[1])
    guard rc == 0 else { close(pipeFDs[0]); return .failed }
    let fd = pipeFDs[0]
    let deadline = Date().addingTimeInterval(10)
    var out = Data()
    var failed = false
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
      let left = deadline.timeIntervalSinceNow
      if left <= 0 { failed = true; break }
      var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let r = poll(&p, 1, Int32(min(left, 1) * 1000))
      if r < 0 { if errno == EINTR { continue }; failed = true; break }
      if r == 0 { continue }
      let n = read(fd, &buf, buf.count)
      if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; failed = true; break }
      if n == 0 { break }
      out.append(contentsOf: buf[0..<n])
      if out.count > 1 << 20 { failed = true; break }
    }
    close(fd)
    if failed { killpg(pid, SIGKILL) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    if !failed { killpg(pid, SIGKILL) }
    let exited = (status & 0x7F) == 0, code = (status >> 8) & 0xFF
    guard !failed, exited, code == 0, case .success(let r) = Core.parseHook(out) else { return .failed }
    return .ok(r)
  }

  static func httpCookie(_ c: Core.CookieSpec) -> HTTPCookie? {
    var p: [HTTPCookiePropertyKey: Any] = [.name: c.name, .value: c.value, .domain: c.domain, .path: c.path]
    if c.secure { p[.secure] = "TRUE" }
    if c.httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
    if let e = c.expires { p[.expires] = Date(timeIntervalSince1970: e) }
    if let s = c.sameSite { p[.sameSitePolicy] = (s == "strict" ? HTTPCookieStringPolicy.sameSiteStrict : .sameSiteLax).rawValue }
    return HTTPCookie(properties: p)
  }
}

// MARK: Extensions and native hosts

enum Trust {
  enum Kind { case folder, file, program }

  /// nil when `path` is trusted, else why not.
  static func check(_ path: String, _ kind: Kind) -> String? {
    guard Core.cleanPath(path) else { return "not a clean path" }
    guard let r = realpath(path, nil) else { return "missing" }
    let real = String(cString: r)
    free(r)
    guard real == path else { return "not its real path" }
    var st = stat()
    guard lstat(path, &st) == 0 else { return "missing" }
    if let why = verdict(st, kind) ?? acl(acl_get_link_np(path, ACL_TYPE_EXTENDED)) { return why }
    if kind == .program, access(path, X_OK) != 0 { return "not executable" }
    // The program is spawned by path, so no folder above it may let someone else swap it.
    if kind == .program {
      var dir = (path as NSString).deletingLastPathComponent
      while true {
        guard lstat(dir, &st) == 0 else { return "parent missing" }
        if let why = verdict(st, .folder) ?? acl(acl_get_link_np(dir, ACL_TYPE_EXTENDED)) { return "parent " + why }
        if dir == "/" { break }
        dir = (dir as NSString).deletingLastPathComponent
      }
    }
    // WebKit reads an extension's files by path, so each must pass the same rule.
    if kind == .folder, let e = FileManager.default.enumerator(atPath: path) {
      for case let rel as String in e {
        let f = path + "/" + rel
        guard lstat(f, &st) == 0 else { return "a file inside: missing" }
        let t = st.st_mode & S_IFMT
        if let why = verdict(st, t == S_IFDIR ? .folder : .file) ?? acl(acl_get_link_np(f, ACL_TYPE_EXTENDED)) { return "a file inside: " + why }
      }
    }
    return nil
  }

  static func verdict(_ st: stat, _ kind: Kind) -> String? {
    let t = st.st_mode & S_IFMT
    if kind == .folder ? t != S_IFDIR : t != S_IFREG { return kind == .folder ? "not a folder" : "not a file" }
    return Core.trustedOwner(uid: st.st_uid, mode: UInt16(st.st_mode), me: uid) ? nil : "owner or mode"
  }

  /// nil unless the access list (which it frees) has an entry that allows any kind of write.
  static func acl(_ a: acl_t?) -> String? {
    guard let a = a else { return nil }
    defer { acl_free(UnsafeMutableRawPointer(a)) }
    let writes: [acl_perm_t] = [ACL_WRITE_DATA, ACL_APPEND_DATA, ACL_DELETE, ACL_DELETE_CHILD, ACL_WRITE_ATTRIBUTES,
                                ACL_WRITE_EXTATTRIBUTES, ACL_WRITE_SECURITY, ACL_CHANGE_OWNER]
    var entry: acl_entry_t?
    var which = ACL_FIRST_ENTRY.rawValue
    while acl_get_entry(a, which, &entry) == 0 {
      which = ACL_NEXT_ENTRY.rawValue
      var tag = ACL_UNDEFINED_TAG
      var perms: acl_permset_t?
      guard acl_get_tag_type(entry, &tag) == 0, acl_get_permset(entry, &perms) == 0 else { return "ACL unreadable" }
      if tag == ACL_EXTENDED_ALLOW, writes.contains(where: { acl_get_perm_np(perms, $0) == 1 }) { return "ACL allows writing" }
    }
    return nil
  }

  enum Host { case ok(String), refused(String) }

  /// A host's program, from its manifest, both checked at the time of the call.
  static func host(manifest path: String, name: String) -> Host {
    if let why = check(path, .file) { return .refused("manifest " + why) }
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return .refused("manifest missing") }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else { return .refused("manifest missing") }
    if let why = verdict(st, .file) ?? acl(acl_get_fd_np(fd, ACL_TYPE_EXTENDED)) { return .refused("manifest " + why) }
    let limit = 64 * 1024
    guard Int(st.st_size) <= limit else { return .refused("manifest not a valid manifest") }
    var buf = [UInt8](repeating: 0, count: limit + 1)
    let n = read(fd, &buf, buf.count)
    guard n >= 0, let program = Core.parseManifest(Data(buf[0..<n]), name: name) else { return .refused("manifest not a valid manifest") }
    if let why = check(program, .program) { return .refused("program " + why) }
    return .ok(program)
  }
}

/// One running native messaging host: stdin and stdout pipes, its own process group, Chrome's framing.
final class NativeHost {
  static var running = 0
  static let limit = 16

  let name: String
  private let pid: pid_t
  private let input: Int32
  private let output: Int32
  private let writes = DispatchQueue(label: "native-host-write")
  private var reader: DispatchSourceRead?
  private var frames = Core.NativeFrames()
  private var closed = false
  var onMessage: ((Any) -> Void)?
  /// The host ended or sent a bad frame: nil for a plain end, else the error text.
  var onEnd: ((String?) -> Void)?
  var onClosed: (() -> Void)?

  private init(name: String, pid: pid_t, input: Int32, output: Int32) {
    self.name = name; self.pid = pid; self.input = input; self.output = output
  }

  static func start(program: String, argument: String, name: String) -> NativeHost? {
    var toHost: [Int32] = [0, 0], fromHost: [Int32] = [0, 0]
    guard pipe(&toHost) == 0 else { return nil }
    guard pipe(&fromHost) == 0 else { Darwin.close(toHost[0]); Darwin.close(toHost[1]); return nil }
    var fa: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fa)
    posix_spawn_file_actions_adddup2(&fa, toHost[0], 0)
    posix_spawn_file_actions_adddup2(&fa, fromHost[1], 1)
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
    var attr: posix_spawnattr_t?
    childAttr(&attr)
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(program), strdup(argument), nil]
    let rc = posix_spawn(&pid, program, &fa, &attr, argv, environ)
    argv.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
    Darwin.close(toHost[0]); Darwin.close(fromHost[1])
    guard rc == 0 else { Darwin.close(toHost[1]); Darwin.close(fromHost[0]); return nil }
    _ = fcntl(fromHost[0], F_SETFL, fcntl(fromHost[0], F_GETFL) | O_NONBLOCK)
    let h = NativeHost(name: name, pid: pid, input: toHost[1], output: fromHost[0])
    running += 1
    let r = DispatchSource.makeReadSource(fileDescriptor: fromHost[0], queue: .main)
    r.setEventHandler { [weak h] in h?.readable() }
    let out = fromHost[0]
    r.setCancelHandler { Darwin.close(out) }
    r.resume()
    h.reader = r
    Log.line("native host \(name): started")
    return h
  }

  private func readable() {
    var buf = [UInt8](repeating: 0, count: 65536)
    let n = read(output, &buf, buf.count)
    if n < 0 { if errno != EAGAIN && errno != EINTR { end(nil) }; return }
    if n == 0 {
      if frames.finish() == .truncated { bad(.truncated) } else { Log.line("native host \(name): ended"); end(nil) }
      return
    }
    let got = frames.feed(Data(buf[0..<n]))
    for v in got.frames where !closed { onMessage?(v) }
    if let e = got.error { bad(e) }
  }

  private func bad(_ e: Core.FrameError) {
    Log.line("native host \(name): bad frame (\(e))")
    end("The native host sent a bad message")
  }

  private func end(_ why: String?) {
    guard !closed else { return }
    let cb = onEnd
    close()
    cb?(why)
  }

  /// False when the message is not JSON, too big, or the host is gone. Writes happen off the main thread.
  func send(_ v: Any) -> Bool {
    guard !closed, let f = Core.nativeFrame(v) else { return false }
    let fd = input
    writes.async {
      f.withUnsafeBytes { p in
        var off = 0
        while off < p.count {
          let n = write(fd, p.baseAddress! + off, p.count - off)
          if n < 0 { if errno == EINTR { continue }; return }
          off += n
        }
      }
    }
    return true
  }

  /// Kills the host's process group, then reaps it; a write blocked on a host that stopped reading fails then.
  func close() {
    guard !closed else { return }
    closed = true
    NativeHost.running -= 1
    onMessage = nil
    onEnd = nil
    reader?.cancel()
    reader = nil
    killpg(pid, SIGKILL)
    let pid = self.pid, input = self.input
    writes.async { Darwin.close(input) }
    DispatchQueue.global().async {
      var st: Int32 = 0
      while waitpid(pid, &st, 0) < 0 && errno == EINTR {}
    }
    let c = onClosed
    onClosed = nil
    c?()
  }
}

func nativeError(_ text: String) -> NSError {
  NSError(domain: "HerdrBrowserTab", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
}

// MARK: Pages

final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

final class Tab: NSObject {
  let id: String
  let view: WKWebView
  var observations: [NSKeyValueObservation] = []
  var crashes: [Double] = []
  /// What tabs.json keeps: the last page committed by a navigation that was not a form POST, with its own
  /// same-document URL changes.
  var page: URL?
  /// The method of the latest main-frame navigation allowed, and whether the committed document came from a POST.
  var method: String?
  var posted = false
  weak var space: Space?
  init(id: String, view: WKWebView, space: Space) { self.id = id; self.view = view; self.space = space }
}

// R20.5: a page tab as the extensions see it.
extension Tab: WKWebExtensionTab {
  func window(for c: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { space }
  func indexInWindow(for c: WKWebExtensionContext) -> Int { space?.tabs.firstIndex { $0 === self } ?? NSNotFound }
  func webView(for c: WKWebExtensionContext) -> WKWebView? { view }
  func title(for c: WKWebExtensionContext) -> String? { view.title }
  func url(for c: WKWebExtensionContext) -> URL? { view.url }
  func isLoadingComplete(for c: WKWebExtensionContext) -> Bool { !view.isLoading }
  func isSelected(for c: WKWebExtensionContext) -> Bool { space?.shown == id }

  func activate(for c: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
    space?.show(id)
    completionHandler(nil)
  }

  func loadURL(_ url: URL, for c: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
    guard Core.mainFrameAllowed(url) else { completionHandler(nativeError("That address is not opened here")); return }
    space?.load(url.absoluteString, in: view)
    completionHandler(nil)
  }

  func close(for c: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
    space?.closeTab(id)
    completionHandler(nil)
  }
}

final class Space: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
  let key: String
  let folder: String
  let store: WKWebsiteDataStore
  var tabs: [Tab] = []
  var shown: String? {
    didSet {
      guard shown != oldValue, let t = current else { return }
      controller?.didActivateTab(t, previousActiveTab: tabs.first { $0.id == oldValue })
    }
  }
  /// R20: set from the space's first hook result with a trusted extension, then fixed.
  var controller: WKWebExtensionController?
  var hostManifests: [String: String] = [:]
  var hosts: [NativeHost] = []
  var nextTab = 1
  var ready = false
  var hookStatus: String?
  var status: String?
  var stale = false
  var out: [[String: Any]] = []
  var outN = 0
  var evals: [[String: Any]] = []
  var evalCount = 0
  var lastState: Data?
  /// The status line after an agent's ask, until the person's next command.
  var agent: String?
  var asksRefused = false
  var saved: [String] = []
  var savedShown = 0
  var closed = false
  weak var app: Helper?

  init(key: String, folder: String, store: WKWebsiteDataStore, app: Helper) {
    self.key = key
    self.folder = folder
    self.store = store
    self.app = app
    super.init()
    restore()
  }

  func config() -> WKWebViewConfiguration {
    let c = WKWebViewConfiguration()
    c.websiteDataStore = store
    c.preferences.javaScriptCanOpenWindowsAutomatically = false
    c.applicationNameForUserAgent = Helper.userAgentName
    c.userContentController.addUserScript(WKUserScript(source: Space.refusals, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    c.userContentController.add(RefusalHandler(self), name: "herdrRefused")
    if let x = controller { c.webExtensionController = x }
    return c
  }

  /// Geolocation and notifications are refused in the page itself: WebKit would otherwise leave a request
  /// unanswered. The message only sets a fixed status line.
  static let refusals = """
  (() => {
    const tell = () => { try { window.webkit.messageHandlers.herdrRefused.postMessage(1) } catch (e) {} };
    const denied = (err) => { tell(); if (typeof err === "function") setTimeout(() => err({ code: 1, message: "User denied Geolocation", PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 }), 0); };
    if (navigator.geolocation) {
      navigator.geolocation.getCurrentPosition = (ok, err) => denied(err);
      navigator.geolocation.watchPosition = (ok, err) => { denied(err); return 0; };
    }
    if (window.Notification) {
      Object.defineProperty(Notification, "permission", { get: () => "denied" });
      Notification.requestPermission = (cb) => { tell(); if (cb) cb("denied"); return Promise.resolve("denied"); };
    }
  })();
  """

  // R2: tabs.json
  func restore() {
    guard let (d, _) = Folder.readSmall(folder + "/tabs.json", limit: 1 << 20),
          let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
    saved = (o["tabs"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["url"] as? String }
      .filter { Core.mainFrameAllowed(URL(string: $0)) }.prefix(50).map { $0 }
    savedShown = (o["shown"] as? NSNumber)?.intValue ?? 0
  }

  func save() {
    guard ready else { return }
    let urls = tabs.map { $0.page?.absoluteString ?? "about:blank" }.filter { Core.mainFrameAllowed(URL(string: $0)) }
    let idx = tabs.firstIndex { $0.id == shown } ?? 0
    if let d = try? JSONSerialization.data(withJSONObject: ["tabs": urls.map { ["url": $0] }, "shown": idx]) {
      _ = Folder.writeAtomic(folder + "/tabs.json", d)
    }
  }

  /// The kept session cookies, then the hook's cookies, are set before any page of this space loads.
  func start() {
    let folder = self.folder
    app?.afterRestore {
      DispatchQueue.global().async {
        let r = Hook.run(folder: folder)
        DispatchQueue.main.async { self.applyHook(r) { self.openSaved() } }
      }
    }
  }

  func applyHook(_ r: Hook.Outcome, then: @escaping () -> Void) {
    switch r {
    case .none: hookStatus = nil; then()
    case .failed:
      hookStatus = "Sign-in hook failed"
      Log.line("space \(key): sign-in hook failed")
      then()
    case .ok(let h):
      hookStatus = nil
      app?.setWatch(h.watch)
      app?.negotiate = h.negotiate
      let group = DispatchGroup()
      if controller == nil {
        group.enter()
        loadExtensions(h.extensions, hosts: h.nativeHosts) { group.leave() }
      }
      var set = 0
      for c in h.cookies {
        guard let hc = Hook.httpCookie(c) else { continue }
        set += 1
        group.enter()
        store.httpCookieStore.setCookie(hc) { group.leave() }
      }
      group.notify(queue: .main) {
        Log.line("space \(self.key): sign-in hook set \(set) cookies")
        then()
      }
    }
    changed()
  }

  /// R20.4: the trusted folders, loaded into this space's own controller before its first page.
  func loadExtensions(_ folders: [String], hosts: [String: String], done: @escaping () -> Void) {
    var trusted: [(Int, String)] = []
    for (i, f) in folders.enumerated() {
      if let why = Trust.check(f, .folder) { Log.line("space \(key): extension \(i + 1) refused: \(why)") } else { trusted.append((i + 1, f)) }
    }
    guard !trusted.isEmpty else { done(); return }
    hostManifests = hosts
    let cfg = WKWebExtensionController.Configuration(identifier: Core.storeUUID(key: key, salt: "extensions:" + Env.salt))
    cfg.defaultWebsiteDataStore = store
    let c = WKWebExtensionController(configuration: cfg)
    c.delegate = self
    controller = c
    Task { @MainActor in
      for (i, f) in trusted {
        do {
          let e = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: f, isDirectory: true))
          let ctx = WKWebExtensionContext(for: e)
          for p in e.requestedPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: p) }
          for m in e.allRequestedMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: m) }
          try c.load(ctx)
          Log.line("space \(key): extension \(i) loaded")
          do { try await ctx.loadBackgroundContent() } catch { Log.line("space \(key): extension \(i) has no background running") }
        } catch {
          Log.line("space \(key): extension \(i) failed to load")
        }
      }
      c.didOpenWindow(self)
      done()
    }
  }

  func load(_ u: String, in v: WKWebView) {
    if u == "about:blank" { v.loadHTMLString("", baseURL: nil) } else if let url = URL(string: u) { v.load(URLRequest(url: url)) }
  }

  func show(_ id: String) {
    guard tabs.contains(where: { $0.id == id }) else { return }
    shown = id
    changed()
    app?.pass()
  }

  func openSaved() {
    guard !closed else { return }
    let urls = saved.isEmpty ? ["about:blank"] : saved
    for u in urls { _ = addTab(view: nil, url: u, show: false) }
    shown = tabs[min(max(savedShown, 0), tabs.count - 1)].id
    // Ready only now: commands that waited apply to the reopened tabs, not between them.
    ready = true
    save()
    app?.pass()
    changed()
  }

  @discardableResult
  func addTab(view given: WKWebView?, url: String?, show: Bool, after: String? = nil) -> WKWebView {
    let v = given ?? WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config())
    v.navigationDelegate = self
    v.uiDelegate = self
    v.autoresizingMask = [.width, .height]
    let t = Tab(id: "t\(nextTab)", view: v, space: self)
    t.page = url.flatMap { URL(string: $0) }
    nextTab += 1
    let props: [(PartialKeyPath<WKWebView>, WKWebExtension.TabChangedProperties)] =
      [(\WKWebView.title, .title), (\WKWebView.url, .URL), (\WKWebView.isLoading, .loading), (\WKWebView.canGoBack, []), (\WKWebView.canGoForward, [])]
    for (kp, p) in props {
      let note: () -> Void = { [weak self, weak t] in
        guard let self = self, let t = t else { return }
        if !p.isEmpty { self.controller?.didChangeTabProperties(p, for: t) }
        // WebKit shows a load's address before it commits; only a committed page's own address is followed.
        if p == .URL, !t.posted, let u = t.view.url, t.view.backForwardList.currentItem?.url == u { t.page = u }
        self.changed()
        if p == .title || p == .URL { self.save() }
      }
      if let k = kp as? KeyPath<WKWebView, String?> { t.observations.append(v.observe(k) { _, _ in note() }) }
      if let k = kp as? KeyPath<WKWebView, URL?> { t.observations.append(v.observe(k) { _, _ in note() }) }
      if let k = kp as? KeyPath<WKWebView, Bool> { t.observations.append(v.observe(k) { _, _ in note() }) }
    }
    if let a = after, let i = tabs.firstIndex(where: { $0.id == a }) { tabs.insert(t, at: i + 1) } else { tabs.append(t) }
    controller?.didOpenTab(t)
    if let u = url { load(u, in: v) }
    if show { shown = t.id }
    save()
    changed()
    app?.pass()
    return v
  }

  func closeTab(_ id: String) {
    guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
    let t = tabs.remove(at: i)
    controller?.didCloseTab(t, windowIsClosing: false)
    app?.dropDialogs(t.view)
    t.observations.removeAll()
    t.view.stopLoading()
    t.view.removeFromSuperview()
    if tabs.isEmpty { addTab(view: nil, url: "about:blank", show: true) }
    if shown == id { shown = tabs[min(i, tabs.count - 1)].id }
    save()
    changed()
    app?.pass()
  }

  var current: Tab? { tabs.first { $0.id == shown } }

  func apply(_ c: Core.Command) {
    guard ready else { return }
    switch c {
    case .back, .forward, .reload, .showTab, .closeTab: status = nil
    default: break
    }
    switch c {
    case .eval, .testKey, .focusPage, .testHideApp, .terminate: break
    default: agent = nil
    }
    switch c {
    case .nav(let text):
      app?.checkWatch()
      switch Core.address(text) {
      case .refused(let why): status = why
      case .url(let u):
        status = nil
        if let v = current?.view { load(u, in: v) }
      }
    case .back: current?.view.goBack()
    case .forward: current?.view.goForward()
    case .reload: current?.view.reload()
    case .stop: current?.view.stopLoading()
    case .newTab:
      if tabs.count >= 50 { status = "At most 50 page tabs in a space" } else { addTab(view: nil, url: "about:blank", show: true) }
    case .closeTab(let id): closeTab(id)
    case .showTab(let id): if tabs.contains(where: { $0.id == id }) { shown = id; app?.pass() }
    case .eval(let js):
      let n = evalCount
      evalCount += 1
      current?.view.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
        var v: String
        switch r {
        case .success(let x): v = (x as? String) ?? ((try? JSONSerialization.data(withJSONObject: x, options: [.fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "\(x)")
        case .failure(let e): v = "error: \(e.localizedDescription)"
        }
        self.evals.append(["n": n, "r": v])
        self.evals = Array(self.evals.suffix(20))
        self.changed()
      }
    case .testKey(let chord): app?.testKey(chord)
    case .focusPage: app?.panel.makeKey(); if let v = current?.view { app?.panel.makeFirstResponder(v) }
    case .testHideApp: NSApp.hide(nil)
    case .terminate: NSApp.terminate(nil)
    }
    changed()
  }

  func request(_ r: [String: Any]) {
    outN += 1
    var o = r
    o["n"] = outN
    out.append(o)
    out = Array(out.suffix(20))
    changed()
  }

  func changed() {
    let s = [hookStatus, status, agent].compactMap { $0 }.joined(separator: " · ")
    var d: [String: Any] = [
      "v": 1,
      "tabs": tabs.map { t -> [String: Any] in
        ["id": t.id, "title": title(t), "url": t.view.url?.absoluteString ?? "about:blank", "loading": t.view.isLoading]
      },
      "shown": shown ?? NSNull(),
      "canBack": current?.view.canGoBack ?? false,
      "canForward": current?.view.canGoForward ?? false,
      "status": ready ? s : (s.isEmpty ? "Starting…" : s),
      "stale": stale,
      "out": out,
    ]
    if Env.test {
      d["evals"] = evals
      d["panel"] = app?.shownKey == key
    }
    guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]), data != lastState else { return }
    if Folder.writeAtomic(folder + "/state.json", data) { lastState = data }
  }

  func shutdown() {
    save()
    closed = true
    hosts.forEach { $0.close() }
    if let c = controller {
      for t in tabs { c.didCloseTab(t, windowIsClosing: true) }
      c.didCloseWindow(self)
      for ctx in c.extensionContexts { try? c.unload(ctx) }
    }
    for t in tabs { app?.dropDialogs(t.view); t.observations.removeAll(); t.view.stopLoading(); t.view.removeFromSuperview() }
    tabs.removeAll()
  }

  // MARK: Native hosts

  enum Started { case host(NativeHost), refused(String) }

  func startHost(_ name: String?, for ctx: WKWebExtensionContext) -> Started {
    guard let n = name, let m = hostManifests[n] else {
      Log.line("space \(key): native host refused: not named by the hook")
      return .refused("No such native host")
    }
    switch Trust.host(manifest: m, name: n) {
    case .refused(let why):
      Log.line("native host \(n) refused: \(why)")
      return .refused("The native host was refused")
    case .ok(let program):
      guard NativeHost.running < NativeHost.limit else {
        Log.line("native host \(n) refused: \(NativeHost.limit) hosts running")
        return .refused("Too many native hosts running")
      }
      guard let h = NativeHost.start(program: program, argument: ctx.baseURL.absoluteString, name: n) else {
        Log.line("native host \(n): failed to start")
        return .refused("The native host did not start")
      }
      hosts.append(h)
      h.onClosed = { [weak self, weak h] in self?.hosts.removeAll { $0 === h } }
      return .host(h)
    }
  }

  // MARK: WKNavigationDelegate

  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, preferences: WKWebpagePreferences,
               decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
    if a.shouldPerformDownload { decisionHandler(.download, preferences); return }
    let url = a.request.url
    if a.targetFrame?.isMainFrame ?? true {
      if !Core.mainFrameAllowed(url) {
        status = "\(url?.scheme ?? "This"): links are not opened here"
        Log.line("space \(key): main-frame \(url?.scheme ?? "-") refused")
        changed()
        decisionHandler(.cancel, preferences)
        return
      }
    } else if !Core.subframeAllowed(url) {
      Log.line("space \(key): subframe \(url?.scheme ?? "-") refused")
      decisionHandler(.cancel, preferences)
      return
    }
    if a.targetFrame?.isMainFrame ?? true, let t = tab(w) { t.method = a.request.httpMethod }
    decisionHandler(.allow, preferences)
  }

  func tab(_ w: WKWebView) -> Tab? { tabs.first { $0.view === w } }

  func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
    guard let t = tab(w) else { return }
    t.posted = t.method == "POST"
    if !t.posted, let u = w.url { t.page = u }
    save()
  }

  func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    let disp = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
    if r.isForMainFrame && (!r.canShowMIMEType || disp.hasPrefix("attachment")) { decisionHandler(.download) } else { decisionHandler(.allow) }
  }

  func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
  func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(e) }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { failed(e) }

  func failed(_ e: Error) {
    let ns = e as NSError
    if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
    if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
    status = ns.localizedDescription
    Log.line("space \(key): load failed (\(ns.domain) \(ns.code))")
    changed()
  }

  func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
    guard let t = tabs.first(where: { $0.view === w }) else { return }
    let r = Core.crashReload(t.crashes, now: Date().timeIntervalSince1970)
    t.crashes = r.times
    Log.line("space \(key): page \(t.id) crashed\(r.reload ? ", reloading" : " again: not reloaded")")
    if r.reload { w.reload(); return }
    status = "This page keeps crashing: press reload to try again"
    changed()
  }

  func webView(_ w: WKWebView, didReceive ch: URLAuthenticationChallenge,
               completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    let ps = ch.protectionSpace
    switch ps.authenticationMethod {
    case NSURLAuthenticationMethodNegotiate, NSURLAuthenticationMethodNTLM:
      let ok = ps.authenticationMethod == NSURLAuthenticationMethodNegotiate
        && Core.negotiate(scheme: ps.protocol, host: ps.host, patterns: app?.negotiate ?? []) == .performDefault
      completionHandler(ok ? .performDefaultHandling : .rejectProtectionSpace, nil)
    case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTMLForm:
      status = "This page asks for a password: Open in Chrome for this"
      changed()
      completionHandler(.rejectProtectionSpace, nil)
    default:
      completionHandler(.performDefaultHandling, nil)
    }
  }

  // MARK: WKUIDelegate

  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? {
    guard tabs.count < 50 else {
      status = "At most 50 page tabs in a space: a new window was not opened"
      changed()
      return nil
    }
    let from = tabs.first { $0.view === w }?.id
    let v = WKWebView(frame: w.frame, configuration: c)
    addTab(view: v, url: nil, show: true, after: from)
    return v
  }

  func webViewDidClose(_ w: WKWebView) {
    if let t = tabs.first(where: { $0.view === w }) { closeTab(t.id) }
  }

  func testAnswer(_ what: String) { app?.testLog(what) }

  func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) {
    let a = NSAlert(); a.messageText = f.securityOrigin.host; a.informativeText = m
    app?.sheet(a, for: w, kind: "alert") { _ in completionHandler() }
  }

  func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
    let a = NSAlert(); a.messageText = f.securityOrigin.host; a.informativeText = m
    a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
    app?.sheet(a, for: w, kind: "confirm") { completionHandler($0 == .alertFirstButtonReturn) }
  }

  func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText: String?, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
    let a = NSAlert(); a.messageText = f.securityOrigin.host; a.informativeText = p
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = Env.test ? "answer" : (defaultText ?? "")
    a.accessoryView = field
    a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
    app?.sheet(a, for: w, kind: "prompt") { completionHandler($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
  }

  func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
    if Env.test {
      // The test picks <test home>/pick when it exists, else cancels.
      let pick = (Env.testHome ?? "/nonexistent") + "/pick"
      let picked = FileManager.default.fileExists(atPath: pick)
      testAnswer(picked ? "open-panel:pick" : "open-panel:cancel")
      completionHandler(picked ? [URL(fileURLWithPath: pick)] : nil)
      return
    }
    let o = NSOpenPanel()
    o.allowsMultipleSelection = p.allowsMultipleSelection
    o.canChooseDirectories = p.allowsDirectories
    o.canChooseFiles = true
    NSApp.activate(ignoringOtherApps: true)
    o.begin { completionHandler($0 == .OK ? o.urls : nil) }
  }

  func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo,
               type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    status = "Camera and microphone: Open in Chrome for this"
    changed()
    decisionHandler(.deny)
  }

  // MARK: WKDownloadDelegate

  func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
    if Env.test, let h = Env.testHome {
      testAnswer("save-panel")
      let dir = h + "/downloads"
      mkdir(dir, 0o700)
      completionHandler(URL(fileURLWithPath: dir + "/download-\(Int(Date().timeIntervalSince1970 * 1000))"))
      return
    }
    let s = NSSavePanel()
    // The page's name is only a suggestion in the name field; the place is the person's choice.
    s.nameFieldStringValue = suggestedFilename.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "_")
    NSApp.activate(ignoringOtherApps: true)
    s.begin { completionHandler($0 == .OK ? s.url : nil) }
  }

  func downloadDidFinish(_ d: WKDownload) { status = "Download finished"; changed() }
  func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) { status = "Download failed: \(e.localizedDescription)"; changed() }
}

// R20.5, R20.6: the space as the extensions' one window, and their native messages.
extension Space: WKWebExtensionWindow, WKWebExtensionControllerDelegate {
  func tabs(for c: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
  func activeTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? { current }
  func windowType(for c: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
  func windowState(for c: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
  func isPrivate(for c: WKWebExtensionContext) -> Bool { false }

  func webExtensionController(_ c: WKWebExtensionController, openWindowsFor ctx: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [self] }

  func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor ctx: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
    app?.shownKey == key ? self : nil
  }

  /// Page tabs opened by an extension: the same URL rules and tab limit as the page's own.
  func openTabs(_ urls: [URL], show: Bool) -> Result<[Tab], NSError> {
    guard urls.allSatisfy({ Core.mainFrameAllowed($0) }) else { return .failure(nativeError("That address is not opened here")) }
    guard tabs.count + max(urls.count, 1) <= 50 else { return .failure(nativeError("At most 50 page tabs in a space")) }
    let views = (urls.isEmpty ? ["about:blank"] : urls.map { $0.absoluteString }).enumerated().map { i, u in
      addTab(view: nil, url: u, show: show && i == 0)
    }
    return .success(views.compactMap { v in tabs.first { $0.view === v } })
  }

  func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing cfg: WKWebExtension.TabConfiguration, for ctx: WKWebExtensionContext,
                              completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
    switch openTabs(cfg.url.map { [$0] } ?? [], show: cfg.shouldBeActive) {
    case .success(let t): completionHandler(t.first, nil)
    case .failure(let e): completionHandler(nil, e)
    }
  }

  func webExtensionController(_ c: WKWebExtensionController, openNewWindowUsing cfg: WKWebExtension.WindowConfiguration, for ctx: WKWebExtensionContext,
                              completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
    switch openTabs(cfg.tabURLs, show: true) {
    case .success: completionHandler(self, nil)
    case .failure(let e): completionHandler(nil, e)
    }
  }

  func webExtensionController(_ c: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier name: String?,
                              for ctx: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
    let h: NativeHost
    switch startHost(name, for: ctx) {
    case .refused(let why): replyHandler(nil, nativeError(why)); return
    case .host(let started): h = started
    }
    var done = false
    let finish: (Any?, Error?) -> Void = { v, e in
      guard !done else { return }
      done = true
      h.close()
      replyHandler(v, e)
    }
    h.onMessage = { [name = h.name] v in Log.line("native host \(name): reply"); finish(v, nil) }
    h.onEnd = { why in finish(nil, nativeError(why ?? "The native host ended without a reply")) }
    guard h.send(message) else { finish(nil, nativeError("The message could not be sent")); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + Env.nativeWait) { finish(nil, nativeError("The native host did not answer in time")) }
  }

  func webExtensionController(_ c: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort, for ctx: WKWebExtensionContext,
                              completionHandler: @escaping ((any Error)?) -> Void) {
    let h: NativeHost
    switch startHost(port.applicationIdentifier, for: ctx) {
    case .refused(let why): completionHandler(nativeError(why)); return
    case .host(let started): h = started
    }
    h.onMessage = { v in port.sendMessage(v, completionHandler: nil) }
    h.onEnd = { why in if let w = why { port.disconnect(throwing: nativeError(w)) } else { port.disconnect() } }
    port.messageHandler = { v, e in
      guard e == nil else { return }
      if !h.send(v ?? NSNull()) { h.close(); port.disconnect(throwing: nativeError("The message could not be sent")) }
    }
    port.disconnectHandler = { _ in h.close() }
    completionHandler(nil)
  }
}

// MARK: Agents' asks

extension Space {
  /// Agent scripts run here, apart from the page's own scripts and globals; refs live only in this world.
  static let agentWorld = WKContentWorld.world(name: "herdr-browser-tab-agent")

  func title(_ t: Tab) -> String {
    (t.view.title?.isEmpty == false ? t.view.title : nil) ?? (t.view.url?.host ?? "New tab")
  }

  func page(_ t: Tab) -> [String: Any] {
    ["tab": t.id, "url": t.view.url?.absoluteString ?? "about:blank", "title": title(t), "loading": t.view.isLoading]
  }

  func tabList() -> [[String: Any]] {
    tabs.map { ["id": $0.id, "title": title($0), "url": $0.view.url?.absoluteString ?? "about:blank", "shown": $0.id == shown] }
  }

  /// Answers left over 60 s are deleted; asks are taken oldest first, each deleted as it is read, and one written
  /// more than 30 s before it is read is dropped unanswered.
  func takeAsks(now: Double) {
    let askDir = folder + "/ask", answerDir = folder + "/answer"
    guard Folder.ensure(askDir), Folder.ensure(answerDir) else {
      if !asksRefused { asksRefused = true; Log.line("space \(key): ask folders refused") }
      return
    }
    asksRefused = false
    var st = stat()
    for name in (try? FileManager.default.contentsOfDirectory(atPath: answerDir)) ?? [] {
      let p = answerDir + "/" + name
      if lstat(p, &st) == 0, now - Folder.mtime(st) > 60 { unlink(p) }
    }
    var found: [(Double, String)] = []
    for name in (try? FileManager.default.contentsOfDirectory(atPath: askDir)) ?? [] where Core.validInputName(name) {
      if lstat(askDir + "/" + name, &st) == 0 { found.append((Folder.mtime(st), name)) }
    }
    for (mtime, name) in found.sorted(by: { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }) {
      let p = askDir + "/" + name
      let data = Folder.readSmall(p, limit: 64 * 1024)?.0
      // What cannot be deleted (a planted folder) is left alone and never answered.
      guard unlink(p) == 0 else { continue }
      if now - mtime > 30 { Log.line("space \(key): an ask older than 30 s dropped"); continue }
      guard let d = data else { Log.line("space \(key): an unreadable ask dropped"); continue }
      let out = answerDir + "/" + name
      switch Core.parseAsk(d) {
      case .failure(let e):
        Log.line("space \(key): agent ask refused")
        reply(out, ["ok": false, "error": e.why])
      case .success(let a): run(a, answer: out)
      }
    }
  }

  func reply(_ path: String, _ o: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    _ = Folder.writeAtomic(path, d)
  }

  func run(_ a: Core.Ask, answer out: String) {
    let target = a.tab.map { id in tabs.first { $0.id == id } } ?? current
    let done: (Tab?, [String: Any]) -> Void = { [weak self] t, o in
      guard let self = self else { return }
      Log.line("space \(self.key): agent \(a.op.rawValue) \(t?.id ?? "-") \(Core.logURL(t?.view.url))")
      if o["ok"] as? Bool == true, let s = Core.agentStatus(a) { self.agent = s; self.changed() }
      self.reply(out, o)
    }
    let fail: (String) -> Void = { done(target, ["ok": false, "error": $0]) }
    switch (a.op, target) {
    case (.tabs, _):
      done(nil, ["ok": true, "tab": shown ?? NSNull(), "tabs": tabList()])
    case (_, nil):
      fail("No page tab \(a.tab ?? "") in this space")
    case (.open, let t?):
      var u = ""
      switch Core.address(a.url) {
      case .refused(let why): fail(why); return
      case .url(let ok): u = ok
      }
      var tab = t
      if a.tab != nil {
        load(u, in: t.view)
      } else {
        guard tabs.count < 50 else { fail("At most 50 page tabs in a space"); return }
        let v = addTab(view: nil, url: u, show: true)
        guard let n = tabs.first(where: { $0.view === v }) else { return }
        tab = n
      }
      whenLoaded(tab) { [weak self] in
        guard let self = self else { return }
        done(tab, ["ok": true].merging(self.page(tab)) { a, _ in a })
      }
    case (.show, let t?):
      show(t.id)
      done(t, ["ok": true, "tab": shown ?? NSNull(), "tabs": tabList()])
    case (.close, let t?):
      closeTab(t.id)
      done(t, ["ok": true, "tab": shown ?? NSNull(), "tabs": tabList()])
    case (.shot, let t?):
      t.view.takeSnapshot(with: nil) { [weak self] img, _ in
        guard let self = self else { return }
        guard let img = img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]), png.count <= 20 << 20,
              Folder.writeAtomic(String(out.dropLast(5)) + ".png", png) else { fail("The page is not on screen: show the Browser tab"); return }
        done(t, ["ok": true].merging(self.page(t)) { a, _ in a })
      }
    case (.read, let t?), (.click, let t?), (.type, let t?), (.key, let t?):
      let js = [.read: Space.readJS, .click: Space.findJS + Space.clickJS, .type: Space.findJS + Space.typeJS, .key: Space.keyJS][a.op]!
      t.view.callAsyncJavaScript(js, arguments: ["target": a.target, "text": a.text, "key": a.key], in: nil, in: Space.agentWorld) { [weak self] r in
        guard let self = self else { return }
        guard case .success(let v) = r, let d = v as? [String: Any] else { fail("The page did not run the request"); return }
        if let e = d["error"] as? String { fail(e); return }
        var o = d.merging(self.page(t)) { a, _ in a }
        o["ok"] = true
        if a.op == .read { o["tabs"] = self.tabList() }
        done(t, o)
      }
    }
  }

  /// Calls `then` once the tab's load has ended (looked at from 0.2 s on), after 15 s, or when the tab is gone.
  func whenLoaded(_ t: Tab, _ then: @escaping () -> Void) {
    let end = DispatchTime.now() + 15
    func check() {
      if !t.view.isLoading || DispatchTime.now() >= end || !tabs.contains(where: { $0 === t }) { then(); return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: check)
  }

  static let readJS = """
  const cap = 200000;
  const all = document.body ? document.body.innerText : "";
  const refs = new Map();
  globalThis.herdrRefs = refs;
  const controls = [];
  const fields = ["INPUT", "SELECT", "TEXTAREA"];
  for (const el of document.querySelectorAll("a[href], button, input, select, textarea, [contenteditable], [role=button]")) {
    if (controls.length >= 300) break;
    if (el.type === "hidden" || !el.getClientRects().length || getComputedStyle(el).visibility === "hidden") continue;
    const n = controls.length + 1;
    refs.set(n, el);
    const c = { ref: "@" + n, tag: el.tagName.toLowerCase() };
    if (el.tagName === "INPUT" || el.tagName === "BUTTON") c.type = el.type;
    const role = el.getAttribute("role");
    if (role) c.role = role;
    // A field's own text is its value, which is never answered.
    const own = fields.includes(el.tagName) || el.isContentEditable ? "" : el.innerText;
    const label = el.labels && el.labels[0] ? el.labels[0].innerText : "";
    const name = el.getAttribute("aria-label") || label || own || el.getAttribute("placeholder") || el.getAttribute("title") || "";
    c.name = name.trim().replace(/\\s+/g, " ").slice(0, 200);
    controls.push(c);
  }
  return { text: all.slice(0, cap), truncated: all.length > cap, controls };
  """

  /// Sets `el` to the one element `target` names, else returns why not.
  static let findJS = """
  let el = null;
  if (target.startsWith("@")) {
    const e = globalThis.herdrRefs ? globalThis.herdrRefs.get(Number(target.slice(1))) : null;
    if (!e || !e.isConnected) return { error: "0 elements match that ref, not 1: read the page again" };
    el = e;
  } else {
    let found;
    try { found = document.querySelectorAll(target); } catch (e) { return { error: "Not a valid CSS selector" }; }
    if (found.length !== 1) return { error: found.length + " elements match that selector, not 1" };
    el = found[0];
  }

  """

  static let clickJS = """
  el.scrollIntoView({ block: "center", inline: "center" });
  if (el.focus) el.focus({ preventScroll: true });
  const r = el.getBoundingClientRect();
  const at = { bubbles: true, cancelable: true, composed: true, view: window, button: 0, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
  const pointer = { ...at, pointerId: 1, isPrimary: true, pointerType: "mouse" };
  el.dispatchEvent(new PointerEvent("pointerdown", { ...pointer, buttons: 1 }));
  el.dispatchEvent(new MouseEvent("mousedown", { ...at, buttons: 1 }));
  el.dispatchEvent(new PointerEvent("pointerup", pointer));
  el.dispatchEvent(new MouseEvent("mouseup", at));
  el.dispatchEvent(new MouseEvent("click", { ...at, detail: 1 }));
  return {};
  """

  static let typeJS = """
  const noText = ["checkbox", "radio", "submit", "button", "reset", "file", "image", "hidden", "range", "color"];
  const field = el.tagName === "TEXTAREA" || (el.tagName === "INPUT" && !noText.includes(el.type));
  if (!field && !el.isContentEditable) return { error: "That element does not take text" };
  el.focus();
  if (field) { try { el.select(); } catch (e) {} }
  else { const s = getSelection(), range = document.createRange(); range.selectNodeContents(el); s.removeAllRanges(); s.addRange(range); }
  const typed = document.execCommand("insertText", false, text);
  if (!typed || (field && el.value !== text)) {
    if (field) Object.getOwnPropertyDescriptor(el.tagName === "INPUT" ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype, "value").set.call(el, text);
    else el.textContent = text;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }
  return {};
  """

  static let keyJS = """
  const names = { enter: "Enter", escape: "Escape", tab: "Tab", up: "ArrowUp", down: "ArrowDown", left: "ArrowLeft", right: "ArrowRight" };
  const el = document.activeElement || document.body;
  const o = { key: names[key], code: names[key], bubbles: true, cancelable: true, composed: true };
  const go = el.dispatchEvent(new KeyboardEvent("keydown", o));
  el.dispatchEvent(new KeyboardEvent("keyup", o));
  if (go && key === "enter") {
    // Called through the prototype: a field named "requestSubmit" shadows the form's own method.
    if (el.tagName === "INPUT" && el.form) HTMLFormElement.prototype.requestSubmit.call(el.form);
    else if (el.tagName === "A" || el.tagName === "BUTTON") el.click();
  }
  if (go && key === "tab") {
    const order = [...document.querySelectorAll("a[href], button, input, select, textarea, [tabindex], [contenteditable]")]
      .filter((e) => !e.disabled && e.tabIndex >= 0 && e.getClientRects().length);
    const next = order[(order.indexOf(el) + 1) % order.length];
    if (next) next.focus();
  }
  return {};
  """
}

final class RefusalHandler: NSObject, WKScriptMessageHandler {
  weak var space: Space?
  init(_ s: Space) { space = s }
  func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
    space?.status = "Location and notifications: Open in Chrome for this"
    space?.changed()
  }
}

// MARK: The helper

struct CopyState {
  var input: Core.Input
  var mtime: Double
  var lastCmd: Int
}

final class Helper: NSObject, NSApplicationDelegate {
  static var userAgentName = "Version/17.0 Safari/605.1.15"
  let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  var spaces: [String: Space] = [:]
  var copies: [String: CopyState] = [:]
  var winner: String?
  var negotiate: [Core.NegotiatePattern] = []
  var watch: [String: String] = [:]
  var lastAlive = Date().timeIntervalSince1970
  var beats: [String: Double] = [:]
  var folderSource: DispatchSourceFileSystemObject?
  var termSource: DispatchSourceSignal?
  var timers: [Timer] = []
  var lockFD: Int32 = -1
  var lastWatchCheck = Date().timeIntervalSince1970
  var store: WKWebsiteDataStore!
  /// Space starts waiting for the kept session cookies to be set; nil once they are.
  var restoring: [() -> Void]? = []

  func applicationDidFinishLaunching(_ n: Notification) {
    try? FileManager.default.createDirectory(atPath: (Env.state as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    for p in [Env.state, Env.state + "/run", Env.state + "/run/in", Env.state + "/spaces"] {
      guard Folder.ensure(p) else { FileHandle.standardError.write(Data("refused folder: \(p)\n".utf8)); exit(1) }
    }
    lockFD = open(Env.state + "/helper.lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { exit(0) }
    let pidText = Data("\(getpid())\n".utf8)
    ftruncate(lockFD, 0)
    _ = pidText.withUnsafeBytes { write(lockFD, $0.baseAddress, $0.count) }
    Log.line("started pid \(getpid())\(Env.test ? " (test)" : "")")
    store = WKWebsiteDataStore(forIdentifier: sharedStoreID())
    restoreSessionCookies()
    if let v = NSDictionary(contentsOfFile: "/Applications/Safari.app/Contents/Info.plist")?["CFBundleShortVersionString"] as? String,
       v.allSatisfy({ $0.isNumber || $0 == "." }), !v.isEmpty {
      Helper.userAgentName = "Version/\(v) Safari/605.1.15"
    }
    menu()
    panel.level = .floating
    panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
      let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      if a?.bundleIdentifier == Env.herdrID { Log.line("herdr quit"); self?.quit() }
      else if Env.test { Log.line("app quit: \(a?.bundleIdentifier ?? "-")") }
    }
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.pass() }
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) ?? e }
    let fd = open(Env.state + "/run/in", O_EVTONLY)
    if fd >= 0 {
      let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
      s.setEventHandler { [weak self] in self?.pass() }
      s.setCancelHandler { close(fd) }
      s.resume()
      folderSource = s
    }
    // A plain kill must still end the native hosts, which run in their own process groups.
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { [weak self] in Log.line("terminated"); self?.quit() }
    term.resume()
    termSource = term
    let slow = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.pass() }
    let fast = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      if self?.panel.isVisible == true { self?.pass() }
    }
    // Common modes: placement and the idle quit go on while a sheet or a menu tracks events.
    for t in [slow, fast] { RunLoop.main.add(t, forMode: .common); timers.append(t) }
    pass()
  }

  func menu() {
    let main = NSMenu()
    let appItem = NSMenuItem(); main.addItem(appItem)
    let appMenu = NSMenu(); appItem.submenu = appMenu
    appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    let editItem = NSMenuItem(); main.addItem(editItem)
    let edit = NSMenu(title: "Edit"); editItem.submenu = edit
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    NSApp.mainMenu = main
  }

  // MARK: Input files

  func readCopies() {
    let dir = Env.state + "/run/in"
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    let now = Date().timeIntervalSince1970
    var seen = Set<String>()
    for name in names where Core.validInputName(name) {
      let path = dir + "/" + name
      // A copy that wrote nothing for the idle time is gone (closed, or Herdr quit), so its file goes too.
      var st = stat()
      if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == uid,
         now - (Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9) >= Env.idle {
        unlink(path)
        continue
      }
      guard let (data, mtime) = Folder.readSmall(path, limit: 256 * 1024),
            let input = Core.parseInput(data, allowEval: Env.test) else { continue }
      seen.insert(name)
      if var c = copies[name] {
        let fresh = input.cmds.filter { $0.n > c.lastCmd }
        c.input = input
        c.mtime = mtime
        // Commands stay unapplied until their space is ready (its hook ran and its saved tabs reopened).
        if !fresh.isEmpty, let s = space(for: input.key), s.ready {
          for f in fresh { s.apply(f.cmd) }
          c.lastCmd = max(c.lastCmd, fresh.map { $0.n }.max() ?? 0)
        }
        copies[name] = c
      } else {
        // Commands present when a file is first seen are not replayed.
        copies[name] = CopyState(input: input, mtime: mtime, lastCmd: input.cmds.map { $0.n }.max() ?? 0)
        Log.line("copy \(name.prefix(16)) for space \(input.key)")
      }
    }
    for k in copies.keys where !seen.contains(k) { copies.removeValue(forKey: k) }
  }

  func alive(_ c: CopyState, now: Double) -> Bool { !c.input.closed && now - c.mtime < Env.idle }

  func space(for key: String) -> Space? {
    if let s = spaces[key] { return s }
    guard Core.validKey(key) else { return nil }
    let folder = Env.state + "/spaces/" + key
    guard Folder.ensure(folder) else { Log.line("space \(key): folder refused"); return nil }
    let s = Space(key: key, folder: folder, store: store, app: self)
    spaces[key] = s
    Log.line("space \(key): opened")
    s.changed()
    s.start()
    return s
  }

  // MARK: The pass

  var passing = false

  func pass() {
    if passing || quitting { return }
    passing = true
    defer { passing = false }
    readCopies()
    let now = Date().timeIntervalSince1970
    let live = copies.filter { alive($0.value, now: now) }
    // A space stays open until 60 s after the last heartbeat of its last copy, even if a copy's file goes bad.
    for c in copies.values where !c.input.closed { beats[c.input.key] = max(beats[c.input.key] ?? 0, c.mtime) }
    beats = beats.filter { now - $0.value < Env.idle }
    if let last = beats.values.max() { lastAlive = max(lastAlive, last) }
    let wanted = Set(beats.keys)
    for k in wanted { _ = space(for: k) }
    for (k, s) in spaces where !wanted.contains(k) {
      Log.line("space \(k): closed")
      if s.current?.view.superview != nil { panel.orderOut(nil) }
      s.shutdown()
      spaces.removeValue(forKey: k)
    }
    for s in spaces.values where s.ready { s.takeAsks(now: now) }
    if beats.isEmpty && now - lastAlive >= Env.idle { Log.line("idle"); quit() }
    if now - lastWatchCheck >= Env.watchEvery { lastWatchCheck = now; checkWatch() }
    place(live)
  }

  var herdrWatch: [pid_t: (NSRunningApplication, NSKeyValueObservation)] = [:]

  /// Herdr's processes. Each is also watched for termination: the workspace notice is not sent for every app.
  func herdrPIDs() -> Set<pid_t> {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: Env.herdrID)
    for a in apps where herdrWatch[a.processIdentifier] == nil {
      herdrWatch[a.processIdentifier] = (a, a.observe(\.isTerminated, options: [.new]) { [weak self] app, _ in
        guard app.isTerminated else { return }
        DispatchQueue.main.async { Log.line("herdr quit"); self?.quit() }
      })
    }
    return Set(apps.map { $0.processIdentifier })
  }

  func herdrFrames(_ pids: Set<pid_t>) -> [Core.Rect] {
    let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return l.compactMap { w in
      guard let p = w[kCGWindowOwnerPID as String] as? Int, pids.contains(pid_t(p)), (w[kCGWindowLayer as String] as? Int) == 0,
            let b = w[kCGWindowBounds as String] as? [String: Double] else { return nil }
      return Core.Rect(x: b["X"] ?? 0, y: b["Y"] ?? 0, w: b["Width"] ?? 0, h: b["Height"] ?? 0)
    }
  }

  func place(_ live: [String: CopyState]) {
    let pids = herdrPIDs()
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let frontOK = Env.test || front == getpid() || (front.map { pids.contains($0) } ?? false)
    let frames = Env.test ? [] : herdrFrames(pids)
    var best: (String, CopyState)?
    var staleKeys = Set<String>()
    for (name, c) in live {
      let i = c.input
      let matches = Env.test || (i.window.map { Core.windowMatches(reported: $0, candidates: frames) } ?? false)
      if i.shown && i.visible && i.placeable && !matches { staleKeys.insert(i.key) }
      let f = Core.ShowFacts(herdrOrHelperFront: frontOK, panelKey: panel.isKeyWindow && winner == name, windowMatches: matches)
      guard Core.mayShow(i, f), spaces[i.key]?.current != nil else { continue }
      if best == nil || c.mtime > best!.1.mtime || (c.mtime == best!.1.mtime && name > best!.0) { best = (name, c) }
    }
    for (k, s) in spaces where s.stale != staleKeys.contains(k) { s.stale = staleKeys.contains(k); s.changed() }
    guard let (name, c) = best, let s = spaces[c.input.key], let tab = s.current, let w = c.input.window, let p = c.input.page else {
      holdDialog()
      if panel.isVisible { panel.orderOut(nil) }
      winner = nil
      noteShown(nil)
      return
    }
    winner = name
    let primary = Double(NSScreen.screens.first?.frame.height ?? 0)
    let r = Core.panelFrame(window: w, page: p, primaryHeight: primary)
    let frame = NSRect(x: r.x, y: r.y, width: r.w, height: r.h)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    if let content = panel.contentView, tab.view.superview !== content {
      holdDialog()
      content.subviews.forEach { $0.removeFromSuperview() }
      tab.view.frame = content.bounds
      content.addSubview(tab.view)
      panel.makeFirstResponder(tab.view)
    }
    // A hidden app's windows never go on screen, and the mod's `open -j` launches it hidden; there is no Dock icon or
    // menu to unhide it from.
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    if !panel.isVisible { panel.orderFrontRegardless() }
    noteShown(c.input.key)
    showDialog()
  }

  /// The space whose page is in the shown panel; its state is rewritten when that changes.
  var shownKey: String?

  func noteShown(_ k: String?) {
    guard k != shownKey else { return }
    let old = shownKey
    shownKey = k
    if let o = old, let s = spaces[o] { s.controller?.didFocusWindow(nil); s.changed() }
    if let n = k, let s = spaces[n] { s.controller?.didFocusWindow(s); s.changed() }
  }

  // MARK: Keys

  /// Gives the keyboard back to Herdr's window: the panel is ordered out and back in without becoming key.
  func handBack() {
    panel.orderOut(nil)
    panel.orderFrontRegardless()
  }

  func key(_ e: NSEvent) -> NSEvent? {
    guard e.window === panel, let name = winner, let c = copies[name], let s = spaces[c.input.key] else { return e }
    let f = e.modifierFlags
    let chords = Core.chords(keyCode: e.keyCode, unshifted: e.characters(byApplyingModifiers: []) ?? "",
                             shifted: e.charactersIgnoringModifiers ?? "", cmd: f.contains(.command), ctrl: f.contains(.control),
                             alt: f.contains(.option), shift: f.contains(.shift))
    if chords.contains(Core.Chord(cmd: true, ctrl: false, alt: false, shift: false, key: "l")) {
      handBack(); s.request(["focus": "address"]); return nil
    }
    if let b = c.input.bindings.first(where: { chords.contains($0.chord) }) {
      handBack(); s.request(["run": b.action]); return nil
    }
    // The standard edit keys go to the page's first responder directly, active app or not.
    let edits: [Core.Chord: String] = [Core.Chord("cmd-c")!: "copy:", Core.Chord("cmd-v")!: "paste:", Core.Chord("cmd-x")!: "cut:",
                                       Core.Chord("cmd-a")!: "selectAll:", Core.Chord("cmd-z")!: "undo:", Core.Chord("cmd-shift-z")!: "redo:"]
    if let sel = chords.lazy.compactMap({ edits[$0] }).first, panel.firstResponder?.tryToPerform(Selector(sel), with: panel) == true {
      testLog("edit:" + sel)
      return nil
    }
    return e
  }

  /// Test switch only: a chord pressed in the page, through the same event path as a real key.
  func testKey(_ chord: String) {
    guard let c = Core.Chord(chord) else { return }
    var flags: NSEvent.ModifierFlags = []
    if c.cmd { flags.insert(.command) }; if c.ctrl { flags.insert(.control) }
    if c.alt { flags.insert(.option) }; if c.shift { flags.insert(.shift) }
    let codes: [String: UInt16] = ["a": 0, "c": 8, "v": 9, "x": 7, "z": 6, "t": 17, "l": 37, "w": 13, "k": 40]
    for down in [true, false] {
      if let ev = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: panel.windowNumber, context: nil, characters: c.key, charactersIgnoringModifiers: c.key,
                                   isARepeat: false, keyCode: codes[c.key] ?? 0) {
        NSApp.postEvent(ev, atStart: false)
      }
    }
  }

  func testLog(_ s: String) {
    guard Env.test, let h = Env.testHome else { return }
    let fd = open(h + "/test.log", O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return }
    let d = Array((s + "\n").utf8)
    _ = d.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    close(fd)
  }

  // MARK: Page dialogs

  struct Dialog {
    let view: WKWebView
    let alert: NSAlert
    let kind: String
    let done: (NSApplication.ModalResponse) -> Void
  }

  var dialogs: [Dialog] = []
  var openDialog: Dialog?

  /// A page's dialog is only ever a sheet on the panel while that page is in it; until then it waits.
  func sheet(_ a: NSAlert, for v: WKWebView, kind: String, _ done: @escaping (NSApplication.ModalResponse) -> Void) {
    dialogs.append(Dialog(view: v, alert: a, kind: kind, done: done))
    showDialog()
    if openDialog?.alert !== a { testLog("held:" + kind) }
  }

  /// `winner`, not `panel.isVisible`: AppKit calls a panel placed off every screen not visible.
  func showDialog() {
    guard openDialog == nil, winner != nil, let content = panel.contentView,
          let i = dialogs.firstIndex(where: { $0.view.superview === content }) else { return }
    let d = dialogs.remove(at: i)
    openDialog = d
    d.alert.beginSheetModal(for: panel) { [weak self] r in
      guard let self = self else { return }
      self.openDialog = nil
      if r == .abort { self.dialogs.insert(d, at: 0) } else { d.done(r); self.showDialog() }
    }
    testLog("sheet:" + d.kind)
    if Env.test { DispatchQueue.main.async { self.panel.endSheet(d.alert.window, returnCode: .alertFirstButtonReturn) } }
  }

  /// The open sheet waits again: its page is leaving the panel.
  func holdDialog() {
    if let d = openDialog { panel.endSheet(d.alert.window, returnCode: .abort) }
  }

  /// A closed page's dialogs are cancelled: WebKit needs each one answered.
  func dropDialogs(_ v: WKWebView) {
    let gone = dialogs.filter { $0.view === v }
    dialogs.removeAll { $0.view === v }
    gone.forEach { $0.done(.alertSecondButtonReturn) }
    if let d = openDialog, d.view === v { panel.endSheet(d.alert.window, returnCode: .alertSecondButtonReturn) }
  }

  // MARK: Watched files

  func stamp(_ p: String) -> String {
    var st = stat()
    guard stat(p, &st) == 0 else { return "-" }
    return "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
  }

  func setWatch(_ paths: [String]) {
    for p in paths where watch[p] == nil { watch[p] = stamp(p) }
  }

  func checkWatch() {
    var changedAny = false
    for (p, old) in watch {
      let now = stamp(p)
      if now != old { watch[p] = now; changedAny = true }
    }
    guard changedAny else { return }
    Log.line("watched file changed: running the sign-in hook again")
    for s in spaces.values where s.ready {
      let folder = s.folder
      DispatchQueue.global().async {
        let r = Hook.run(folder: folder)
        DispatchQueue.main.async { s.applyHook(r) {} }
      }
    }
  }

  /// The Quit item and an AppleEvent quit come here through NSApplication.terminate.
  func applicationWillTerminate(_ n: Notification) { quit() }

  var quitting = false

  func quit() {
    guard !quitting else { return }
    quitting = true
    for s in spaces.values { s.shutdown() }
    keepSessionCookies()
    Log.line("quit")
    exit(0)
  }

  // MARK: The shared store and its session cookies

  /// The id in <state>/store (0600); else, chosen once, the store on disk with the most bytes (an earlier version's
  /// per-space store, or the one used before the state folder was deleted), or a new one.
  func sharedStoreID() -> UUID {
    let path = Env.state + "/store"
    if let (d, _) = Folder.readSmall(path, limit: 64, mode: 0o600),
       let u = UUID(uuidString: String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) { return u }
    let dir = NSHomeDirectory() + "/Library/WebKit/" + (Bundle.main.bundleIdentifier ?? "-") + "/WebsiteDataStore"
    let id: UUID
    if let u = Folder.largestStore(in: dir) {
      id = u
      Log.line("shared store: the one with the most data")
    } else {
      // "@all" is no valid space key, so this is no space's old store.
      id = Core.storeUUID(key: "@all", salt: Env.salt)
      Log.line("shared store: new")
    }
    _ = Folder.writeAtomic(path, Data((id.uuidString + "\n").utf8))
    return id
  }

  func afterRestore(_ f: @escaping () -> Void) {
    if restoring != nil { restoring?.append(f) } else { f() }
  }

  /// The file is deleted as it is read, so its cookies are set back at most once.
  func restoreSessionCookies() {
    let path = Env.state + "/session-cookies"
    let ready = { let q = self.restoring ?? []; self.restoring = nil; q.forEach { $0() } }
    var st = stat()
    guard lstat(path, &st) == 0 else { ready(); return }
    guard let d = Folder.takePrivate(path, limit: 1 << 20), let cs = Core.sessionCookies(d) else {
      Log.line("session cookies file refused")
      ready()
      return
    }
    let group = DispatchGroup()
    var n = 0
    for c in cs {
      guard let hc = Hook.httpCookie(c) else { continue }
      n += 1
      group.enter()
      store.httpCookieStore.setCookie(hc) { group.leave() }
    }
    group.notify(queue: .main) {
      Log.line("restored \(n) session cookies")
      ready()
    }
  }

  /// WebKit never writes a cookie with no expiry to disk, so they are kept here for the next start. Waits at most 2 s,
  /// first for a restore still setting the last ones back (their file is already gone).
  func keepSessionCookies() {
    guard let store = store else { return }
    let end = Date().addingTimeInterval(2)
    func spin(until: () -> Bool) {
      while !until() && Date() < end { _ = RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.05))) }
    }
    spin { restoring == nil }
    var done = false
    store.httpCookieStore.getAllCookies { all in
      done = true
      let keep = all.filter { $0.isSessionOnly }.map {
        Core.CookieSpec(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path, secure: $0.isSecure,
                        httpOnly: $0.isHTTPOnly, expires: nil, sameSite: $0.sameSitePolicy?.rawValue.lowercased())
      }
      let path = Env.state + "/session-cookies"
      let d = Core.sessionCookiesData(keep)
      if keep.isEmpty {
        unlink(path)
      } else if d.count > 1 << 20 || !Folder.writeAtomic(path, d) {
        Log.line("session cookies not kept: over 1 MiB, or the file was not written")
        return
      }
      Log.line("kept \(keep.count) session cookies (\(Set(keep.map { $0.domain }).count) sites)")
    }
    spin { done }
    if !done { Log.line("session cookies not kept: the cookie store did not answer in 2 s") }
  }
}

@main
enum Main {
  static let helper = Helper()
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = helper
    app.run()
  }
}
