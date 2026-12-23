# Contributing

Nothing is pushed to `main` directly:

1. Make the change on a branch and run `make test`. It needs no account and leaves your own chats alone.
2. Open a pull request and embed a screenshot in its description. Drag a PNG, JPEG, or WebP into GitHub, or use a Markdown image with a public raw GitHub URL. For changes without a visible app result, capture relevant verification output.
3. Once the required Test and Screenshot checks pass, squash and merge. The title becomes a line in the release notes.

GitHub then tests `main` again and publishes the next version. Versions are whole numbers (1, 2, 3), taken from the release tags, so there is no number to change in the code.

After a change to what chats can read, or an update to T3, Claude Code or Codex, also run `scripts/check.sh models`. It asks Claude and Codex to break the rules, which needs both accounts and uses a little of each plan.
