# Agent instructions

## Keep published material generic

- In documentation, examples, comments, tests, fixtures, and screenshots, use reserved domains such as `example.com` or `example.invalid`, or clearly marked placeholders such as `YOUR_WORKSPACE_ID`. Never copy real workspace names, Slack IDs or permalinks, internal hostnames or URLs, personal or corporate email addresses, credentials, or tokens into the repo.
- Keep real settings in local, untracked configuration (for example, `~/.rex-browse/handlers.json`) and secrets in the appropriate credential store. Do not commit local configs, logs, or generated builds.
- Before pushing or publishing, review the diff, commit messages, and author/committer metadata. For a publication or visibility change, review the full reachable history and all branches and tags; a later edit does not remove data from an earlier commit. Use a GitHub noreply address for commits rather than a corporate address.
- On shared machines, use per-command credentials when another GitHub identity is needed. Never switch the active `gh` account or put a token in a Git remote URL, command output, or tracked file.
