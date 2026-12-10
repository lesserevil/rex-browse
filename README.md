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

`./uninstall.sh` restores the previous browser and removes everything.

## Logs

`~/.rex-browse/log` records every click: who sent it, which session and
host it resolved to, and where the pane opened.
