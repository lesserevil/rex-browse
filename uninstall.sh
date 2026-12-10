#!/bin/sh
# Removes rex-browse and gives the browser role back to the app it replaced.
set -eu

app="$HOME/Applications/RexBrowse.app"
state="$HOME/.rex-browse"
prev="$state/previous-browser"

if [ -f "$prev" ] && [ -d "$(cat "$prev")" ]; then
  previous="$(cat "$prev")"
  restore="$state/restore.swift"
  cat >"$restore" <<'SWIFT'
import AppKit
let app = URL(fileURLWithPath: CommandLine.arguments[1])
let group = DispatchGroup()
for scheme in ["http", "https"] {
  group.enter()
  NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme) { _ in group.leave() }
}
group.wait()
SWIFT
  swift "$restore" "$previous" >/dev/null 2>&1 || true
  rm -f "$restore"
  echo "rex-browse: links open with $(basename "$previous" .app) again"
fi
rm -f "$prev"
rm -rf "$app"
echo "rex-browse removed."
