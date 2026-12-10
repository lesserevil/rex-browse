#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 REX_WINDOWS_HOST" >&2
  exit 2
fi
host=$1
case "$host" in ''|*[!a-zA-Z0-9._-]*) echo "Invalid Rex host label" >&2; exit 2 ;; esac
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
state="$HOME/.rex-browse/windows-hosts"
sid=$(rex -S "$host" ls --json | jq -r '.sessions[0].session_id // empty')
if [ -z "$sid" ]; then
  sid=$(rex -S "$host" new --json --shell=none rex-browse-install -- cmd.exe | jq -er .session_id)
  trap 'rex -S "$host" kill "$sid" >/dev/null 2>&1 || true' EXIT
fi

check='if ($PSVersionTable.PSVersion.Major -lt 5) { exit 1 }; $node = Get-Command node.exe -ErrorAction Stop; & $node.Source -e "process.exit(Number(process.versions.node.split(String.fromCharCode(46))[0]) < 22 ? 1 : 0)"; exit $LASTEXITCODE'
block=$(rex -S "$host" run -s "$sid" --focus=false --wait --json --shell=none -- powershell.exe -NoProfile -NonInteractive -Command "$check") || {
  echo "rex-browse: $host must run Windows with Node.js 22 or later on PATH" >&2
  exit 1
}
[ -n "$block" ]
rex -S "$host" cp -s "$sid" "$here/windows/browser.cjs" :rex-browse-windows.cjs
mkdir -p "$state"
: >"$state/$host"
echo "rex-browse: installed native browser on $host"
