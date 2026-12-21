# Contributing

Nothing is pushed to `main` directly:

1. Make the change on a branch and run `make test`. It needs no account and leaves your own chats alone.
2. Open a pull request. GitHub runs the same tests.
3. Once they pass, squash and merge. The title becomes a line in the release notes.

GitHub then tests `main` again and publishes the next version. Versions are whole numbers (1, 2, 3), taken from the release tags, so there is no number to change in the code.

After a change to what chats can read, or an update to T3, Claude Code or Codex, also run `scripts/check.sh models`. It asks Claude and Codex to break the rules, which needs both accounts and uses a little of each plan.
