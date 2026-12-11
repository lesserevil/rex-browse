# rex-browse

Click a link in a Rex terminal and it opens with **terminal-browser** — a
real Chromium rendered into the terminal with the kitty graphics protocol —
in a split of the session you clicked in, on this Mac or on the host the
session lives on.

Rex opens a clicked link with the default browser. RexBrowse is that
default: it receives the URL, works out which session the click came from
(the session the Rex app last showed, which it also keeps for remote
hosts), and opens the pane there. Links clicked outside Rex open in your
normal browser.

## Install

```sh
git clone https://github.com/lesserevil/rex-browse
cd rex-browse && ./install.sh
```

You need Rex, `terminal-browser` (`brew install terminal-browser`), and the
Xcode command line tools. The installer builds the helper app, makes it the
default browser (saving the previous one), and deploys terminal-browser to
every host in the background.

`./uninstall.sh` restores the previous browser and removes the local helper.

## Native Windows Rex hosts (preview)

From the Mac running RexBrowse, run `./deploy-windows.sh HOST` once for each
Windows Rex host. The host needs Node.js 22+ on the Rex server's PATH and
Google Chrome or Microsoft Edge installed. No WSL is used. Deployment copies
`rex-browse-windows.cjs` to the Rex user's home directory and enables that Rex
host label on the Mac. Re-run the command to update the Windows helper.

If the native Windows `terminal-browser` bundle is installed in
`%LOCALAPPDATA%\terminal-browser`, RexBrowse uses it instead of the preview.
Otherwise HTTP(S) links use a disposable headless Chromium profile on the
Windows host. Both paths resolve Windows `localhost` URLs on the host.
Click, scroll, type, or press Esc to close. This preview is not a Windows
port of `terminal-browser`: it does not provide its tabs, persistent profile,
or agent commands. If the pane can't start, RexBrowse opens the link in the
Mac's previous browser instead.

To disable a host, remove `~/.rex-browse/windows-hosts/HOST` on the Mac. To
remove the remote helper, delete `rex-browse-windows.cjs` from the Rex user's
Windows home directory.

## Logs

`~/.rex-browse/log` records every click: who sent it, which session and
host it resolved to, and where the pane opened.

## TOTP passthrough (rexotp)

Sites that need a one-time code from an authenticator app work in the
terminal-browser pane too:

```sh
rexotp add github.com                  # paste the base32 secret or otpauth:// URI
rexotp ls                              # labels with live codes
rexotp fill                            # fill the open tab's code field
rexotp fill --submit                   # ...and press Enter
rexotp fill --label github.com         # override the hostname match
```

`fill` matches the secret by the tab's hostname, finds the code field —
`autocomplete="one-time-code"` first, then heuristics on name, placeholder and
input mode — and types the current code. Codes near a period boundary roll to
the next value so what gets typed is still valid when you submit. Secrets live
in the macOS Keychain; `~/.rex-browse/totp.json` holds only labels and
parameters. The first fill asks macOS for Keychain access; "Always Allow"
makes later fills silent.

## Opening links in non-browser apps (handlers.json)

RexBrowse routes a link to a native app instead of a terminal-browser pane
when the host is listed in `~/.rex-browse/handlers.json`. Routing applies to
clicks from any browser, not just Rex:

```json
{
  "slack.com":        { "slack": { "team": "YOUR_WORKSPACE_ID" } },
  "your-workspace.slack.com": { "slack": { "team": "YOUR_WORKSPACE_ID" } },
  "app.slack.com":    { "slack": { "team": "YOUR_WORKSPACE_ID" } },
  "zoom.us":          { "app": "Zoom" },
  "example.com":      { "scheme": "myapp" },
  "example.org":      { "command": "open -a mpv {url}" }
}
```

- `slack` — rewrites `https://…/archives/C…/p…` permalinks into
  `slack://channel?team=…&id=…&message=…` deep links (`p`-timestamps become
  `seconds.microseconds`; `/client/TEAM/CHAN` paths and bare workspace links
  map too). The Slack app accepts plain https URLs but silently ignores them,
  so the rewrite is what makes it land on the right message. Find the team id
  once in a browser at `app.slack.com/client/T…-or-E…/C…`. `C…` channels map
  to `slack://channel`, `G…` group messages to `slack://group`.
- `app` — `open -a <name> <url>`, for apps that accept https URLs.
- `scheme` — rewrites `https://` to the given scheme and keeps host and path.
- `command` — shell command with `{url}` substituted.

Edit the file and clicks pick it up immediately; no restart needed.
