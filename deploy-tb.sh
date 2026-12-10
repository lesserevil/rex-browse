#!/bin/sh
# deploy-tb.sh [HOST...] — install terminal-browser on each named Rex host
# (default: every host rex knows). terminal-browser renders web pages in the
# terminal with the kitty graphics protocol, so a pane on any host shows a
# real browser.
set -eu

# Run a shell snippet on HOST in SESSION and print what the terminal shows.
on_host() { # host session snippet
  res="$(rex -S "$1" run -s "$2" --label rexweb-deploy --keep-open --json --wait -- sh -c "$3" 2>/dev/null)" || return 1
  bid="$(printf '%s' "$res" | jq -r '.block_ids[0] // empty')"
  [ -n "$bid" ] || return 1
  out="$(rex -S "$1" capture -s "$2" -b "$bid" --trim 2>/dev/null)"
  rex -S "$1" block close -s "$2" -b "$bid" >/dev/null 2>&1 || true
  printf '%s' "$out"
}

first_session() { rex -S "$1" ls --json 2>/dev/null | jq -r '.sessions[0].session_id // empty'; }

hosts="${*:-$(rex hosts --json 2>/dev/null | jq -r '.hosts[].host.label' | sort -u)}"
for h in $hosts; do
  [ -n "$h" ] || continue
  sid="$(first_session "$h")"
  if [ -z "$sid" ]; then
    sid="$(rex -S "$h" new rexweb-deploy --json 2>/dev/null | jq -r '.session_id // empty')"
    [ -n "$sid" ] || { echo "skip $h: no session to run the installer in" >&2; continue; }
  fi
  result="$(on_host "$h" "$sid" 'curl -fsSL https://terminal-browser.sh/install | bash >/dev/null 2>&1 && test -x "$HOME/.local/bin/terminal-browser" && "$HOME/.local/bin/terminal-browser" --version 2>&1 | head -1 && echo DEPLOY_OK')" || result=""
  case "$result" in
    *DEPLOY_OK*) echo "deployed terminal-browser to $h ($(printf '%s' "$result" | grep -o 'v[0-9.]*' | head -1))" ;;
    *) echo "couldn't deploy terminal-browser to $h: $result" >&2 ;;
  esac
done
