// rexotp: TOTP passthrough for rex-browse / terminal-browser.
//
// Stores Time-based One-Time Password secrets in the macOS Keychain (the
// binary holds no secrets) with metadata in ~/.rex-browse/totp.json, and can
// fill the current code into the one-time-code field of the tab that
// terminal-browser has open. Enroll with a base32 secret or the otpauth://
// URI a site shows for authenticator setup.
//
//   rexotp add <label> [--secret BASE32 | --uri otpauth://...]   (stdin if absent)
//   rexotp ls                        list labels (no secrets)
//   rexotp rm <label>
//   rexotp code <label> [--json]     print the current code
//   rexotp fill [--browser key] [--tab id] [--label label] [--submit]
//
// fill matches the tab's origin against labels (exact host or a
// subdomain of it), finds the code field — autocomplete="one-time-code"
// first, then heuristics — and fills it the way a user would type it.

import CryptoKit
import Foundation

let service = "rex-browse.otp"
let index = FileManager.default.homeDirectoryForCurrentUser
  .appendingPathComponent(".rex-browse/totp.json")

func die(_ message: String) -> Never {
  FileHandle.standardError.write(Data("rexotp: \(message)\n".utf8))
  exit(1)
}

func run(_ launchPath: String, _ args: [String], input: String? = nil) -> (status: Int32, out: String, err: String) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: launchPath)
  process.arguments = args
  let out = Pipe(), err = Pipe()
  process.standardOutput = out
  process.standardError = err
  if let input {
    let inp = Pipe()
    process.standardInput = inp
    inp.fileHandleForWriting.write(Data(input.utf8))
    inp.fileHandleForWriting.closeFile()
  }
  do { try process.run() } catch { die("couldn't run \(launchPath): \(error.localizedDescription)") }
  let outData = out.fileHandleForReading.readDataToEndOfFile()
  let errData = err.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
}

// ---------------------------------------------------------------- base32 / otpauth

func base32decode(_ raw: String) -> Data? {
  let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
  let chars = raw.uppercased().filter { $0 != "=" && $0 != " " && $0 != "-" }
  var bits = 0, value = 0
  var data = Data()
  for ch in chars {
    guard let digit = alphabet.firstIndex(of: ch) else { return nil }
    value = (value << 5) | digit
    bits += 5
    if bits >= 8 {
      data.append(UInt8((value >> (bits - 8)) & 0xff))
      bits -= 8
    }
  }
  return data.isEmpty ? nil : data
}

struct Enrollment {
  var secret: Data
  var digits: Int
  var period: Int
  var algorithm: String  // SHA1 | SHA256
}

func parseEnrollment(raw: String) -> Enrollment? {
  let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  if trimmed.lowercased().hasPrefix("otpauth://") {
    guard let url = URLComponents(string: trimmed) else { return nil }
    let items = url.queryItems ?? []
    func item(_ key: String) -> String? { items.first { $0.name == key }?.value }
    guard let secretText = item("secret"), let secret = base32decode(secretText) else { return nil }
    return Enrollment(secret: secret,
                      digits: Int(item("digits") ?? "") ?? 6,
                      period: Int(item("period") ?? "") ?? 30,
                      algorithm: (item("algorithm") ?? "SHA1").uppercased())
  }
  guard let secret = base32decode(trimmed) else { return nil }
  return Enrollment(secret: secret, digits: 6, period: 30, algorithm: "SHA1")
}

// ---------------------------------------------------------------- TOTP

func hmacDigest(_ secret: Data, _ message: Data, algorithm: String) -> Data {
  let key = SymmetricKey(data: secret)
  switch algorithm {
  case "SHA256": return Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
  case "SHA512": return Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
  default: return Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
  }
}

func hotp(secret: Data, counter: UInt64, digits: Int, algorithm: String) -> String {
  var big = counter.bigEndian
  let counterData = withUnsafeBytes(of: &big) { Data($0) }
  let digest = hmacDigest(secret, counterData, algorithm: algorithm)
  let offset = Int(digest.last! & 0x0f)
  let bin = (UInt32(digest[offset]) & 0x7f) << 24
    | (UInt32(digest[offset + 1]) & 0xff) << 16
    | (UInt32(digest[offset + 2]) & 0xff) << 8
    | UInt32(digest[offset + 3]) & 0xff
  let modulus = UInt32(pow(10, Double(digits)))
  return String(format: "%0\(digits)d", bin % modulus)
}

// Returns the code for "now". Near the end of a period the code that will
// still be valid when the user submits is more useful, so use the next one.
func totp(_ enrollment: Enrollment, at date: Date = Date()) -> (code: String, remaining: Int) {
  let step = UInt64(enrollment.period)
  let elapsed = UInt64(date.timeIntervalSince1970)
  let counter = elapsed / step
  let remaining = Int(step - (elapsed % step))
  let useNext = remaining < 5
  let code = hotp(secret: enrollment.secret,
                  counter: useNext ? counter + 1 : counter,
                  digits: enrollment.digits,
                  algorithm: enrollment.algorithm)
  return (code, useNext ? remaining + Int(step) : remaining)
}

// ---------------------------------------------------------------- store

struct Entry: Codable {
  var label: String
  var digits: Int
  var period: Int
  var algorithm: String
}

func loadEntries() -> [Entry] {
  guard let data = try? Data(contentsOf: index),
        let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
  return entries
}

func saveEntries(_ entries: [Entry]) {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  try? FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
  guard let data = try? encoder.encode(entries) else { die("couldn't encode \(index.path)") }
  try? data.write(to: index, options: .atomic)
}

func keychainSecret(label: String) -> String? {
  let (status, out, _) = run("/usr/bin/security",
                             ["find-generic-password", "-s", service, "-a", label, "-w"])
  guard status == 0 else { return nil }
  return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

// ---------------------------------------------------------------- commands

func cmdAdd(_ args: [String]) {
  var label: String?
  var raw: String?
  var i = 0
  while i < args.count {
    switch args[i] {
    case "--secret": i += 1; if i < args.count { raw = args[i] } else { die("--secret needs a value") }
    case "--uri": i += 1; if i < args.count { raw = args[i] } else { die("--uri needs a value") }
    default:
      if label == nil { label = args[i] } else { die("unexpected argument \(args[i])") }
    }
    i += 1
  }
  if raw == nil {
    print("paste the base32 secret or otpauth:// URI, then press return:")
    raw = readLine()
  }
  guard let raw, var enrollment = parseEnrollment(raw: raw) else { die("couldn't parse the secret or otpauth URI") }

  // Label from the URI when there isn't one on the command line.
  if label == nil, raw.lowercased().hasPrefix("otpauth://"),
     let url = URLComponents(string: raw),
     let pathLabel = url.path.split(separator: "/").last {
    label = pathLabel.removingPercentEncoding
  }
  guard var label else { die("no label: pass one, or use an otpauth:// URI that names the account") }
  label = label.replacingOccurrences(of: " ", with: "-")
  enrollment.algorithm = enrollment.algorithm.isEmpty ? "SHA1" : enrollment.algorithm
  guard ["SHA1", "SHA256", "SHA512"].contains(enrollment.algorithm) else { die("unsupported algorithm \(enrollment.algorithm)") }

  let add = run("/usr/bin/security", ["add-generic-password", "-s", service, "-a", label,
                                      "-w", secretText(raw)])
  // The Keychain stores the base32 text so it round-trips.
  guard add.status == 0 else { die("keychain add failed: \(add.err.trimmingCharacters(in: .whitespacesAndNewlines))") }
  var entries = loadEntries().filter { $0.label != label }
  entries.append(Entry(label: label, digits: enrollment.digits, period: enrollment.period, algorithm: enrollment.algorithm))
  entries.sort { $0.label < $1.label }
  saveEntries(entries)
  print("stored \(label) (\(enrollment.algorithm), \(enrollment.digits) digits, \(enrollment.period)s)")
}

func secretText(_ raw: String) -> String {
  // Keep the secret as given (base32 or full URI); TOTP only needs base32,
  // so strip otpauth URIs down to their secret parameter.
  if raw.lowercased().hasPrefix("otpauth://"), let url = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
     let secret = url.queryItems?.first(where: { $0.name == "secret" })?.value {
    return secret
  }
  return raw.trimmingCharacters(in: .whitespacesAndNewlines)
}

func cmdLs() {
  let entries = loadEntries()
  if entries.isEmpty { print("no secrets enrolled — rexotp add <label>"); return }
  for entry in entries {
    let (code, remaining) = totp(enrollment(for: entry))
    print("\(entry.label)  \(code)  (\(remaining)s)")
  }
}

func enrollment(for entry: Entry) -> Enrollment {
  Enrollment(secret: base32decode(keychainSecret(label: entry.label) ?? "") ?? Data(),
             digits: entry.digits, period: entry.period, algorithm: entry.algorithm)
}

func cmdCode(_ args: [String]) {
  let json = args.contains("--json")
  let labels = args.filter { !$0.hasPrefix("--") }
  guard let label = labels.first else { die("usage: rexotp code <label> [--json]") }
  guard let entry = loadEntries().first(where: { $0.label == label }) else {
    die("no secret for \(label) — see rexotp ls")
  }
  let (code, remaining) = totp(enrollment(for: entry))
  if json {
    print("{\"label\":\"\(label)\",\"code\":\"\(code)\",\"remaining\":\(remaining)}")
  } else {
    print(code)
  }
}

func cmdRm(_ args: [String]) {
  guard let label = args.first(where: { !$0.hasPrefix("--") }) else { die("usage: rexotp rm <label>") }
  _ = run("/usr/bin/security", ["delete-generic-password", "-s", service, "-a", label])
  saveEntries(loadEntries().filter { $0.label != label })
  print("removed \(label)")
}

// ---------------------------------------------------------------- fill

func findTool(_ name: String) -> String? {
  for root in ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"] {
    let p = root + "/" + name
    if FileManager.default.isExecutableFile(atPath: p) { return p }
  }
  return nil
}

func terminalBrowser(args: [String], selectors: [String] = []) -> String? {
  guard let tool = findTool("terminal-browser") else { die("terminal-browser isn't installed") }
  let (status, out, err) = run(tool, ["action"] + selectors + ["--"] + args)
  guard status == 0 else { die("terminal-browser action \(args.first ?? "") failed: \(err.trimmingCharacters(in: .whitespacesAndNewlines))") }
  return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

// Marks the best OTP input with data-rexotp and reports what it found.
let detectJS = """
(() => {
  const vis = el => el.getClientRects().length > 0 &&
    getComputedStyle(el).visibility !== 'hidden' && !el.disabled && !el.readOnly;
  const inputs = [...document.querySelectorAll('input:not([type=hidden])')].filter(vis);
  document.querySelectorAll('[data-rexotp]').forEach(el => el.removeAttribute('data-rexotp'));
  let best = null, score = -1;
  for (const el of inputs) {
    let s = 0;
    const hay = [el.name, el.id, el.placeholder, el.autocomplete, el.getAttribute('aria-label'),
                 el.closest('label')?.textContent, el.dataset.testid, el.dataset.testId]
      .join(' ').toLowerCase();
    if (el.autocomplete === 'one-time-code') s += 100;
    if (/\\botp\\b|one.?time|2fa|two.?factor|authenticator|verification|security.?code/.test(hay)) s += 30;
    if (el.inputMode === 'numeric' || el.type === 'tel' || el.type === 'number') s += 10;
    const ml = parseInt(el.maxLength);
    if (ml === 6 || ml === 8) s += 15;
    if (/^\\s*\\d\\s*\\d\\s*\\d/.test(el.placeholder)) s += 10;
    if (el.type === 'password' || el.type === 'email') s -= 25;
    if (s > score) { score = s; best = el; }
  }
  if (!best || score < 10) return JSON.stringify({found: false});
  best.setAttribute('data-rexotp', '');
  return JSON.stringify({found: true, autocomplete: best.autocomplete === 'one-time-code',
                         id: best.id || null, name: best.name || null});
})()
"""

func cmdFill(_ args: [String]) {
  var selectors: [String] = []
  var submit = false
  var forcedLabel: String?
  var i = 0
  while i < args.count {
    switch args[i] {
    case "--browser": i += 1; selectors += ["--browser", args[i]]
    case "--tab": i += 1; selectors += ["--tab", args[i]]
    case "--label": i += 1; forcedLabel = args[i]
    case "--submit": submit = true
    default: die("unknown option \(args[i])")
    }
    i += 1
  }

  guard let urlText = terminalBrowser(args: ["get", "url"], selectors: selectors),
        let url = URL(string: urlText), let host = url.host else {
    die("couldn't read the active tab's URL")
  }

  let label: String
  if let forcedLabel {
    label = forcedLabel
  } else {
    let candidates = loadEntries().filter {
      host == $0.label.lowercased() || host.lowercased().hasSuffix("." + $0.label.lowercased())
    }
    guard let match = candidates.first else {
      die("no secret for \(host) — enrolled: \(loadEntries().map { $0.label }.joined(separator: ", "))")
    }
    label = match.label
  }
  guard let entry = loadEntries().first(where: { $0.label == label }) else {
    die("no secret for \(label) — see rexotp ls")
  }
  let (code, _) = totp(enrollment(for: entry))

  guard let detection = terminalBrowser(args: ["eval", detectJS], selectors: selectors) else { exit(1) }
  if ProcessInfo.processInfo.environment["REXOTP_DEBUG"] != nil { print("DEBUG detection: \(detection)") }
  guard let data = detection.data(using: .utf8),
        // agent-browser eval returns its value JSON-encoded, so unwrap a top-level string first.
        let parsed: Any = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? nil,
        let object: [String: Any] = {
          if let object = parsed as? [String: Any] { return object }
          if let encoded = parsed as? String, let inner = encoded.data(using: .utf8),
             let object = (try? JSONSerialization.jsonObject(with: inner, options: [.fragmentsAllowed])) as? [String: Any] { return object }
          return nil
        }(),
        object["found"] as? Bool == true else {
    die("no one-time-code field found on \(host)")
  }
  guard let _ = terminalBrowser(args: ["fill", "[data-rexotp]", code], selectors: selectors) else { exit(1) }
  if submit {
    _ = terminalBrowser(args: ["press", "Enter"], selectors: selectors)
  }
  let mode = (object["autocomplete"] as? Bool) == true ? "autocomplete field" : "heuristic match"
  print("filled \(code) into \(host) (\(mode), secret \(label))\(submit ? " and submitted" : "")")
}

// ---------------------------------------------------------------- main

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
  print("usage: rexotp <add|ls|code|rm|fill> [args]  — try rexotp add --help")
  exit(1)
}
args.removeFirst()
switch command {
case "add": cmdAdd(args)
case "ls": cmdLs()
case "code": cmdCode(args)
case "rm": cmdRm(args)
case "fill": cmdFill(args)
case "--help", "help":
  print("""
  rexotp — TOTP passthrough for terminal-browser

    rexotp add <label> [--secret BASE32 | --uri otpauth://…]   stdin if absent
    rexotp ls                        labels with live codes
    rexotp code <label> [--json]
    rexotp rm <label>
    rexotp fill [--browser key] [--tab id] [--label label] [--submit]
                 fill the active terminal-browser tab's code field
  """)
default: die("unknown command \(command) — try rexotp help")
}
