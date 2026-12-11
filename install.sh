#!/bin/sh
# rex-browse: clicks on links in Rex terminals open terminal-browser panes in
# the session the click came from — on this Mac or on any host.
#
# Installs the helper app and makes it the default browser for http/https,
# then deploys terminal-browser to every host. Safe to run again.
set -eu

here="$(cd "$(dirname "$0")" && pwd -P)"
arch="$(uname -m)"
app="$HOME/Applications/RexBrowse.app"
state="$HOME/.rex-browse"
prev="$state/previous-browser"

fail() { echo "rex-browse: $*" >&2; exit 1; }

command -v rex >/dev/null 2>&1 || fail "the rex command isn't on PATH. Install Rex first."
[ -x "$HOME/.local/bin/terminal-browser" ] || command -v terminal-browser >/dev/null 2>&1 ||
  fail "terminal-browser isn't installed. Run: brew install terminal-browser"
command -v swiftc >/dev/null 2>&1 || fail "swiftc isn't available. Install the Xcode command line tools."

# ------------------------------------------------------------------ app

mkdir -p build/RexBrowse.app/Contents/MacOS "$state"
swiftc -O -swift-version 5 -target "$arch-apple-macos13" "$here/Sources/RexBrowse.swift" \
  -o build/RexBrowse.app/Contents/MacOS/RexBrowse
cp "$here/app/Info.plist" build/RexBrowse.app/Contents/Info.plist
codesign --force --sign - build/RexBrowse.app
mkdir -p "$HOME/Applications"
rm -rf "$app" && cp -R build/RexBrowse.app "$app/"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREG" -f "$app" 2>/dev/null || true

# ------------------------------------------------------------------ rexotp

# TOTP passthrough: secrets in the Keychain, codes filled into the
# terminal-browser tab. Installed on PATH so it works from any pane.
mkdir -p "$HOME/.local/bin"
swiftc -O -swift-version 5 -target "$arch-apple-macos13" "$here/Sources/RexOtp.swift" \
  -o "$HOME/.local/bin/rexotp"
echo "rexotp installed to $HOME/.local/bin/rexotp (rexotp help)"

# ------------------------------------------------------------------ default browser

# The previous browser is recorded so uninstall can restore it. This comes
# before the hosts deployment, which can take many minutes.
probe="https://example.com"
current="$(swift -e 'import AppKit
print(NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)?
  .path ?? "")' 2>/dev/null | tail -1)"
if [ "$current" != "$app" ]; then
  [ -n "$current" ] && printf '%s' "$current" >"$prev"
  reg="$state/register.swift"
  cat >"$reg" <<'SWIFT'
import AppKit
let app = URL(fileURLWithPath: CommandLine.arguments[1])
let group = DispatchGroup()
for scheme in ["http", "https"] {
  group.enter()
  NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme) { _ in group.leave() }
}
group.wait()
var now: String?
for _ in 0..<30 {
  now = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)?.path
  if now == app.path { break }
  usleep(100_000)
}
print(now == app.path ? "ok" : "macOS didn't change the default browser")
SWIFT
  result="$(swift "$reg" "$app" 2>&1)" || result=""
  rm -f "$reg"
  [ "$result" = "ok" ] &&
    echo "rex-browse: RexBrowse is now the default browser (the previous one is saved)" ||
    echo "rex-browse: $result" >&2
fi

# ------------------------------------------------------------------ hosts

"$here/deploy-tb.sh" &
deploy_pid=$!
echo "deploying terminal-browser to every host in the background (pid $deploy_pid)"
echo "rex-browse installed."
echo "Click a link in any Rex terminal: it opens with terminal-browser in a"
echo "split of the session you clicked in, on this Mac or on its host."
