// browser-tab: opens, reads and acts on the Browser tab of the Herdr space this terminal is in. It writes one ask
// file into that space's state folder and prints the helper's answer. The space comes only from HC_TERMINAL_ID.
import Darwin
import Foundation

@main
enum Cli {
  static let env = ProcessInfo.processInfo.environment
  static let home = env["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()
  static let state = env["HERDR_BROWSER_TAB_HOME"].flatMap { $0.hasPrefix("/") ? $0 + "/state" : nil } ?? home + "/.local/state/herdr-browser-tab"
  /// The test switch only may point the fallback at another opener.
  static let opener = (env["HERDR_BROWSER_TAB_TEST"] == "1" ? env["HERDR_BROWSER_TAB_OPENER"] : nil) ?? "/usr/bin/open"
  static let noTab = "No Browser tab is running in this space: open one (palette: Browser) or show it once"
  static let ops: Set<String> = ["open", "read", "click", "type", "key", "tabs", "show", "close", "shot"]
  static let usage = """
  usage: browser-tab open [--tab <id>] <address>
         browser-tab <address>                   (as $BROWSER: http, https or about:blank)
         browser-tab read [--tab <id>]
         browser-tab click [--tab <id>] <@n|selector>
         browser-tab type [--tab <id>] <@n|selector> <text>
         browser-tab key [--tab <id>] enter|escape|tab|up|down|left|right
         browser-tab tabs | show <id> | close <id>
         browser-tab shot [--tab <id>] <file.png>
  -- ends the options (browser-tab type @3 -- -5).

  """

  static func main() { exit(run(Array(CommandLine.arguments.dropFirst()))) }

  struct Request { var ask: [String: Any]; var file: String?; var browser = false }

  static func parse(_ argv: [String]) -> Result<Request, Core.AskError> {
    func bad(_ s: String) -> Result<Request, Core.AskError> { .failure(Core.AskError(s)) }
    guard let op = argv.first else { return bad("no command") }
    if argv.count == 1, !ops.contains(op), op.contains(":") { return .success(Request(ask: ["op": "open", "url": op], browser: true)) }
    guard ops.contains(op) else { return bad("unknown command \(op.debugDescription)") }
    var tab: String?
    var words: [String] = []
    var ended = false
    var i = 1
    while i < argv.count {
      let w = argv[i]
      i += 1
      if !ended && w == "--" { ended = true; continue }
      if !ended && w == "--tab" {
        guard tab == nil else { return bad("--tab given twice") }
        guard i < argv.count else { return bad("--tab needs a page tab id") }
        tab = argv[i]
        i += 1
        continue
      }
      if !ended && w.hasPrefix("-") { return bad("unknown option \(w.debugDescription)") }
      words.append(w)
    }
    if let t = tab {
      guard !["tabs", "show", "close"].contains(op) else { return bad("\(op) takes no --tab") }
      guard Core.validTabID(t) else { return bad("not a page tab id: \(t.debugDescription)") }
    }
    let want = ["open": 1, "read": 0, "click": 1, "type": 2, "key": 1, "tabs": 0, "show": 1, "close": 1, "shot": 1][op]!
    guard words.count == want else { return bad("\(op) takes \(want) word\(want == 1 ? "" : "s"), got \(words.count)") }
    var ask: [String: Any] = ["op": op]
    if let t = tab { ask["tab"] = t }
    var file: String?
    switch op {
    case "open": ask["url"] = words[0]
    case "click", "type":
      guard Core.validTarget(words[0]) else { return bad("not a ref (@<n>) or a selector of at most 1024 characters") }
      ask["target"] = words[0]
      if op == "type" {
        guard words[1].utf8.count <= Core.textLimit else { return bad("text of at most 32 KiB") }
        ask["text"] = words[1]
      }
    case "key":
      guard Core.agentKeys.contains(words[0]) else { return bad("not a key: \(words[0].debugDescription)") }
      ask["key"] = words[0]
    case "show", "close":
      guard Core.validTabID(words[0]) else { return bad("not a page tab id: \(words[0].debugDescription)") }
      ask["tab"] = words[0]
    case "shot":
      guard !words[0].isEmpty else { return bad("shot needs a file name") }
      file = words[0]
    default: break
    }
    return .success(Request(ask: ask, file: file))
  }

  static func run(_ argv: [String]) -> Int32 {
    var req: Request
    switch parse(argv) {
    case .failure(let e):
      FileHandle.standardError.write(Data("browser-tab: \(e.why)\n\(usage)".utf8))
      return 2
    case .success(let r): req = r
    }
    if let u = req.ask["url"] as? String {
      switch Core.address(u) {
      case .refused(let why): return say(["ok": false, "error": why], 1)
      case .url(let ok): req.ask["url"] = ok
      }
    }
    if let f = req.file {
      var st = stat()
      if lstat(f, &st) == 0 { return say(["ok": false, "error": "\(f) exists: name a new file"], 1) }
    }
    let key: String
    switch findSpace() {
    case .refused(let why): return say(["ok": false, "error": why], 1)
    case .none: return req.browser ? fallback(req) : say(["ok": false, "error": "This terminal is not in a Herdr space"], 1)
    case .key(let k): key = k
    }
    guard alive(key) else { return req.browser ? fallback(req) : say(["ok": false, "error": noTab], 3) }
    let code = ask(key, req)
    return code == 3 && req.browser ? fallback(req) : code
  }

  /// Only an http or https address goes to the system opener; its normalised form never starts with "-".
  static func fallback(_ req: Request) -> Int32 {
    guard let u = req.ask["url"] as? String, u.hasPrefix("http://") || u.hasPrefix("https://") else { return say(["ok": false, "error": noTab], 3) }
    guard let r = tool(opener, [u]), r.code == 0 else { return say(["ok": false, "error": "The address could not be handed to the system browser"], 1) }
    return 0
  }

  // MARK: The space

  enum Found { case key(String), none, refused(String) }

  static func findSpace() -> Found {
    guard let raw = env["HC_TERMINAL_ID"], !raw.isEmpty else { return .none }
    guard Core.validTerminalID(raw) else { return .refused("HC_TERMINAL_ID is not a Herdr terminal id") }
    guard let herdr = onPath("herdr-app") else { return .none }
    guard let ls = tool(herdr, ["ls"]), ls.code == 0 else { return .refused("herdr-app ls failed") }
    var id = raw
    var seen: Set<String> = [raw]
    for hop in 0...8 {
      switch Core.spaceOf(ls: ls.out, id: id) {
      case nil: return .refused("herdr-app ls did not list the spaces")
      case .some(.ambiguous): return .refused("This terminal is listed in more than one space")
      case .some(.space(let s)): return Core.spaceKey(s).map { .key($0) } ?? .refused("This space can't have a browser")
      case .some(.none): break
      }
      guard hop < 8, let hc = onPath("hc"), let r = tool(hc, ["get", id, "--json"]), r.code == 0,
            let d = (try? JSONSerialization.jsonObject(with: r.out)) as? [String: Any],
            let parent = d["parent"] as? String, Core.validTerminalID(parent), seen.insert(parent).inserted else { return .none }
      id = parent
    }
    return .none
  }

  static func onPath(_ name: String) -> String? {
    for dir in (env["PATH"] ?? "").split(separator: ":") where dir.hasPrefix("/") {
      let p = dir + "/" + name
      var st = stat()
      if stat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, access(p, X_OK) == 0 { return p }
    }
    return nil
  }

  /// Runs a program with no shell, stdin and stderr at /dev/null, killed after 10 s.
  static func tool(_ path: String, _ args: [String]) -> (code: Int32, out: Data)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if p.isRunning { p.terminate() } }
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, out)
  }

  // MARK: The channel

  /// A helper runs for this user and a mod copy of this space wrote its input file within the last 60 s.
  static func alive(_ key: String) -> Bool {
    if tool("/usr/bin/pgrep", ["-x", "-U", "\(getuid())", "HerdrBrowserTab"])?.code == 1 { return false }
    let dir = state + "/run/in"
    let now = Date().timeIntervalSince1970
    for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where Core.validInputName(name) {
      guard let (d, mtime) = Folder.readSmall(dir + "/" + name, limit: 256 * 1024), let i = Core.parseInput(d),
            i.key == key, !i.closed, now - mtime < 60 else { continue }
      return true
    }
    return false
  }

  static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

  static func ask(_ key: String, _ req: Request) -> Int32 {
    let sp = state + "/spaces/" + key
    for p in [state, state + "/spaces", sp, sp + "/ask", sp + "/answer"] where !Folder.ensure(p) {
      return say(["ok": false, "error": "The browser's state folder is not private (a symlink or someone else's)"], 1)
    }
    let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    let name = String((0..<16).map { _ in letters.randomElement()! })
    let path = sp + "/ask/" + name + ".json"
    guard let data = try? JSONSerialization.data(withJSONObject: req.ask), data.count <= 64 * 1024 else {
      return say(["ok": false, "error": "The request is over 64 KiB"], 1)
    }
    guard Folder.writeAtomic(path, data, tmp: sp + "/ask/." + name + ".json") else { return say(["ok": false, "error": "The request could not be written"], 1) }
    let start = now()
    var st = stat()
    // The helper deletes an ask when it takes it; one not taken in 15 s means no Browser tab is answering.
    while lstat(path, &st) == 0 {
      if now() - start > 15 { unlink(path); return say(["ok": false, "error": noTab], 3) }
      usleep(50_000)
    }
    let answer = sp + "/answer/" + name + ".json"
    let png = sp + "/answer/" + name + ".png"
    defer { unlink(png) }
    while now() - start < 50 {
      if let (d, _) = Folder.readSmall(answer, limit: 8 << 20) {
        unlink(answer)
        guard var o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return say(["ok": false, "error": "The Browser tab gave no answer"], 1) }
        let ok = o["ok"] as? Bool == true
        if ok, let f = req.file {
          if let why = copyShot(png, to: f) { return say(["ok": false, "error": why], 1) }
          o["file"] = f
        }
        return say(o, ok ? 0 : 1)
      }
      usleep(50_000)
    }
    return say(["ok": false, "error": "The Browser tab took the request but did not answer"], 1)
  }

  /// Copies the helper's PNG to a new file: never over an existing path and never through a symlink.
  static func copyShot(_ from: String, to: String) -> String? {
    guard let (d, _) = Folder.readSmall(from, limit: 20 << 20) else { return "The screenshot was not written" }
    let fd = open(to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
    guard fd >= 0 else { return "\(to): \(String(cString: strerror(errno)))" }
    let ok = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
    close(fd)
    if !ok { unlink(to); return "\(to): the screenshot could not be written" }
    return nil
  }

  static func say(_ o: [String: Any], _ code: Int32) -> Int32 {
    let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{\"ok\":false}".utf8)
    FileHandle.standardOutput.write(d + Data("\n".utf8))
    return code
  }
}
