// RexBrowse: turns clicks on links in Rex terminals into terminal-browser
// panes in the session the click came from.
//
// Rex opens a clicked link with the default browser. As that default, this
// app receives the URL, works out which session the click came from — the
// session Rex's app last showed, which it keeps current, including sessions
// on other hosts — and opens terminal-browser in a split of that session.
// Links clicked outside Rex go to the browser rexweb... to the browser this
// app replaced.

import AppKit

let home = FileManager.default.homeDirectoryForCurrentUser.path
let dir = home + "/.rex-browse"
let logPath = dir + "/log"

func log(_ message: String) {
  let line = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium) + " " + message + "\n"
  if !FileManager.default.fileExists(atPath: logPath) {
    FileManager.default.createFile(atPath: logPath, contents: nil)
  }
  if let handle = FileHandle(forWritingAtPath: logPath) {
    defer { handle.closeFile() }
    if handle.seekToEndOfFile() > 1_000_000 { handle.truncateFile(atOffset: 0) }
    handle.seekToEndOfFile()
    handle.write(Data(line.utf8))
  }
}

func findTool(_ name: String) -> String? {
  for root in ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"] {
    let p = root + "/" + name
    if FileManager.default.isExecutableFile(atPath: p) { return p }
  }
  return nil
}

// ---------------------------------------------------------------- handler dispatch

// handlers.json maps a host to a non-browser destination for its links:
//
//   { "your-workspace.slack.com": { "slack": { "team": "YOUR_WORKSPACE_ID" } },
//     "zoom.us":          { "app": "Zoom" },
//     "example.com":      { "command": "open -a mpv {url}" } }
//
// "slack" rewrites permalink forms into slack:// deep links (the app accepts
// the https URL but ignores it); "app" opens the URL in a named application;
// "command" runs a shell command with {url} substituted.
struct SlackHandler: Codable { var team: String }
struct Handler: Codable {
  var app: String?
  var scheme: String?
  var slack: SlackHandler?
  var command: String?
}

func loadHandlers() -> [String: Handler] {
  let path = dir + "/handlers.json"
  guard let data = FileManager.default.contents(atPath: path) else { return [:] }
  do { return try JSONDecoder().decode([String: Handler].self, from: data) }
  catch { log("handlers.json is invalid: \(error.localizedDescription)"); return [:] }
}

func handler(for host: String, in handlers: [String: Handler]) -> Handler? {
  let host = host.lowercased()
  for (key, handler) in handlers {
    if key.hasPrefix("*.") {
      let domain = String(key.dropFirst(2)).lowercased()
      if host == domain || host.hasSuffix("." + domain) { return handler }
    } else if host == key.lowercased() {
      return handler
    }
  }
  return nil
}

// https://your-workspace.slack.com/archives/C123/p1700000000123456 —
// the p-timestamp is epoch-microseconds, so the deep-link message id is
// seconds . last-six-digits. /client/TEAM/CHAN[/ts] paths from app.slack.com
// map the same way; anything else just focuses the workspace.
func slackDeepLink(_ url: URL, team: String) -> URL? {
  let parts = url.path.split(separator: "/").map(String.init)
  if parts.count >= 2, parts[0] == "archives" {
    let channel = parts[1]
    var query = "team=\(team)&id=\(channel)"
    if parts.count >= 3 {
      var message = parts[2]
      if message.hasPrefix("p") { message.removeFirst() }
      if message.count > 6 {
        let split = message.index(message.endIndex, offsetBy: -6)
        message = "\(message[..<split]).\(message[split...])"
      }
      query += "&message=\(message)"
    }
    let kind = channel.hasPrefix("G") ? "group" : "channel"
    return URL(string: "slack://\(kind)?\(query)")
  }
  if parts.count >= 3, parts[0] == "client" {
    var query = "team=\(parts[1])&id=\(parts[2])"
    if parts.count >= 4, parts[3].contains(".") { query += "&message=\(parts[3])" }
    return URL(string: "slack://channel?\(query)")
  }
  return URL(string: "slack://open?team=\(team)")
}

// Returns true when the URL went to a non-browser handler.
func dispatch(_ url: URL) -> Bool {
  guard let host = url.host, let handler = handler(for: host, in: loadHandlers()) else { return false }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
  if let team = handler.slack?.team {
    guard let deep = slackDeepLink(url, team: team) else { return false }
    process.arguments = [deep.absoluteString]
    log("dispatched \(url.absoluteString) to Slack as \(deep.absoluteString)")
  } else if let app = handler.app {
    process.arguments = ["-a", app, url.absoluteString]
    log("dispatched \(url.absoluteString) to \(app)")
  } else if let scheme = handler.scheme {
    var rewritten = URLComponents(url: url, resolvingAgainstBaseURL: false)
    rewritten?.scheme = scheme
    guard let rewritten, let target = rewritten.url else { return false }
    process.arguments = [target.absoluteString]
    log("dispatched \(url.absoluteString) to \(scheme)://")
  } else if let command = handler.command, command.contains("{url}") {
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command, "sh", url.absoluteString]
    log("dispatched \(url.absoluteString) through command")
  } else { return false }
  do { try process.run() } catch { log("dispatch failed: \(error)"); return false }
  return true
}

func rex(_ args: [String], timeout: String? = nil) -> Data? {
  guard let bin = findTool("rex") else { return nil }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: bin)
  var all = args
  if let timeout { all = ["--timeout", timeout] + all }
  process.arguments = all
  let out = Pipe(), err = Pipe()
  process.standardOutput = out
  process.standardError = err
  do { try process.run() } catch { log("rex failed: \(error)"); return nil }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  let errorText = err.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  if process.terminationStatus != 0 {
    let message = String(data: errorText, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    log("rex \(args.prefix(3).joined(separator: " ")) failed (\(process.terminationStatus))\(message.isEmpty ? "" : ": " + message)")
    return nil
  }
  return data
}

// The session the Rex app last showed, in its own id form — short for this
// machine's server, full for sessions on other hosts.
func focusedSession() -> String? {
  let domain = "com.superlogical.rex" as CFString
  CFPreferencesAppSynchronize(domain)
  guard let data = CFPreferencesCopyAppValue("Workspace.lastFocusedSession" as CFString, domain) as? Data,
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
  return object["sessionID"] as? String
}

// The title of the frontmost Rex window, when macOS lets us read titles.
func frontTitle() -> String? {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for window in list {
    let owner = window[kCGWindowOwnerName as String] as? String ?? ""
    guard (window[kCGWindowLayer as String] as? Int) == 0,
          owner == "Rex" || owner.hasPrefix("Rex ") else { continue }
    if let name = window[kCGWindowName as String] as? String, !name.isEmpty {
      var label = name
      if let range = label.range(of: " - ", options: .backwards) { label = String(label[range.upperBound...]) }
      return label
    }
  }
  return nil
}

func sessionID(where match: ([String: Any]) -> Bool, host: String?) -> String? {
  var args: [String] = []
  if let host { args += ["-S", host, "--timeout", "4s"] }
  args += ["ls", "--json"]
  guard let data = rex(args),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let sessions = object["sessions"] as? [[String: Any]] else { return nil }
  for session in sessions where match(session) {
    if let id = session["session_id"] as? String { return id }
  }
  return nil
}

func hostLabels() -> [String] {
  guard let data = rex(["hosts", "--json"]),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let hosts = object["hosts"] as? [[String: Any]] else { return [] }
  return hosts.compactMap { ($0["host"] as? [String: Any])?["label"] as? String }.filter { !$0.isEmpty }
}

var resolutionCache: [String: (host: String?, session: String, at: Date)] = [:]
var deadHosts: [String: Date] = [:]

func idMatches(_ session: [String: Any], _ tails: [String]) -> Bool {
  guard let id = (session["session_id"] as? String)?.lowercased() else { return false }
  return tails.contains { id == $0 || id.hasSuffix($0) }
}

func resolve(_ url: URL) -> (host: String?, session: String)? {
  let hint = focusedSession()
  let label = frontTitle()
  log("click \(url.absoluteString) hint \(hint ?? "none") label \(label ?? "none")")
  let key = hint ?? label ?? ""
  if !key.isEmpty, let cached = resolutionCache[key], Date().timeIntervalSince(cached.at) < 300 {
    return (cached.host, cached.session)
  }
  let tails: [String]
  if let hint, !hint.isEmpty {
    let h = hint.lowercased()
    tails = [h, h.count > 2 ? String(h.dropFirst(2)) : h].filter { !$0.isEmpty }
  } else { tails = [] }

  if !tails.isEmpty, let id = sessionID(where: { idMatches($0, tails) }, host: nil) {
    resolutionCache[key] = (nil, id, Date())
    return (nil, id)
  }
  if let label, !label.isEmpty, let id = sessionID(where: { ($0["label"] as? String) == label }, host: nil) {
    resolutionCache[key] = (nil, id, Date())
    return (nil, id)
  }

  let hosts = hostLabels().filter { !(deadHosts[$0].map { Date().timeIntervalSince($0) < 300 } ?? false) }
  let group = DispatchGroup()
  let lock = NSLock()
  var found: (String, String)?
  var dead: [String] = []
  for host in hosts {
    group.enter()
    DispatchQueue.global().async {
      defer { group.leave() }
      var matched: String?
      if !tails.isEmpty, let id = sessionID(where: { idMatches($0, tails) }, host: host) { matched = id }
      if matched == nil, let label, !label.isEmpty,
         let id = sessionID(where: { ($0["label"] as? String) == label }, host: host) { matched = id }
      lock.lock()
      if let m = matched { if found == nil { found = (host, m) } } else { dead.append(host) }
      lock.unlock()
    }
  }
  group.wait()
  for h in dead { deadHosts[h] = Date() }
  if let (host, id) = found {
    resolutionCache[key] = (host, id, Date())
    return (host, id)
  }
  return nil
}

func openWindows(host: String, session: String, url: URL) -> Bool {
  let encodedURL = Data(url.absoluteString.utf8).base64EncodedString()
  let script = """
    $ErrorActionPreference = 'Stop'
    $url = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('\(encodedURL)'))
    $native = Join-Path $env:LOCALAPPDATA 'terminal-browser/bin/terminal-browser.exe'
    if (Test-Path -LiteralPath $native -PathType Leaf) {
      & $native open $url
      exit $LASTEXITCODE
    }
    $node = Get-Command node.exe
    & $node.Source (Join-Path $env:USERPROFILE 'rex-browse-windows.cjs') $url
    exit $LASTEXITCODE
    """
  guard let encodedScript = script.data(using: .utf16LittleEndian)?.base64EncodedString() else { return false }
  let remote = ["-S", host]
  guard let data = rex(remote + ["split", "-s", session, "--split=right", "--label", "browser",
                                "--shell=none", "--json", "--", "powershell.exe", "-NoProfile",
                                "-NonInteractive", "-EncodedCommand", encodedScript]),
        let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let block = (result["block_ids"] as? [String])?.first else { return false }
  let pane = ["-s", session, "-b", block]
  let statusArgs = ["api", "call", "-s", session, "com.superlogical.terminal.program_status",
                    "{\"block_id\":\"\(block)\",\"args\":{}}"]
  let deadline = Date().addingTimeInterval(25)
  while Date() < deadline {
    if let status = rex(remote + statusArgs, timeout: "4s"),
       let result = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
       let records = result["records"] as? [[String: Any]],
       records.contains(where: { $0["app"] as? String == "terminal-browser" && $0["id"] as? String == "browser" && $0["state"] as? String == "idle" }) {
      return true
    }
    if let capture = rex(remote + ["capture", "--trim"] + pane, timeout: "4s"),
       String(decoding: capture, as: UTF8.self).contains("RexBrowse ready | Esc: close") { return true }
    Thread.sleep(forTimeInterval: 0.25)
  }
  _ = rex(remote + ["block", "close", "-s", session, block], timeout: "5s")
  return false
}

func openInSession(host: String?, session: String, url: URL) -> Bool {
  if let host, FileManager.default.fileExists(atPath: dir + "/windows-hosts/" + host) {
    return openWindows(host: host, session: session, url: url)
  }
  var head = host.map { ["-S", $0] } ?? []
  head += ["split", "-s", session, "--split=right", "--label", "browser", "--shell=none", "--"]
  let command: [String]
  if host != nil {
    command = ["sh", "-c", "exec \"$HOME/.local/bin/terminal-browser\" open \"$1\"", "sh", url.absoluteString]
  } else {
    guard let tool = findTool("terminal-browser") else { return false }
    command = [tool, "open", url.absoluteString]
  }
  return rex(head + command) != nil
}

func forward(_ url: URL) {
  let previous = (try? String(contentsOfFile: dir + "/previous-browser", encoding: .utf8))?
    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
  let browser = previous.isEmpty ? "Safari" : previous
  process.arguments = ["-a", browser, url.absoluteString]
  try? process.run()
  log("passed \(url.absoluteString) to \(browser)")
}

func handle(_ url: URL, fromRex: Bool) {
  guard url.scheme == "http" || url.scheme == "https" else { forward(url); return }
  if dispatch(url) { return }  // hosts with their own app, in any browser
  guard fromRex else { forward(url); return }
  guard let target = resolve(url) else {
    log("couldn't tell which session the click came from; passing \(url.absoluteString) on")
    forward(url)
    return
  }
  log("opening \(url.absoluteString) in session \(target.session)\(target.host.map { " on host " + $0 } ?? "")")
  if openInSession(host: target.host, session: target.session, url: url) { return }
  log("opening the pane failed; passing \(url.absoluteString) on")
  forward(url)
}

final class Delegate: NSObject, NSApplicationDelegate {
  func applicationWillFinishLaunching(_ notification: Notification) {
    NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURLEvent(_:reply:)),
                                                 forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
  }

  @objc func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: raw) else { return }
    let pid = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value ?? 0
    let sender = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
    log("link from \(sender.isEmpty ? "pid \(pid)" : sender)")
    handle(url, fromRex: sender.hasPrefix("com.superlogical.rex"))
  }

  func application(_ sender: NSApplication, open urls: [URL]) {
    urls.forEach { handle($0, fromRex: false) }
  }
}

let delegate = Delegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.accessory)
log("RexBrowse started")
app.run()
