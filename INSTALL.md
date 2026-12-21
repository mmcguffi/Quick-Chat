# Installing Quick Chat

You need a Mac with macOS 14 or later and:

- **Swift 6**, from Xcode or the Xcode Command Line Tools (`xcode-select --install`).
- **T3’s command-line tool.** If you have the T3 Code app, open it once and it sets this up. Otherwise run `curl -fsSL https://t3.codes/install.sh | sh`.
- **A signed-in provider**, such as Claude or Codex. You can also sign in later from **Models and Accounts** in Quick Chat’s Settings (**⌘,**).

To check the first two:

```sh
swift --version
"$HOME/.t3/bin/t3" --version || "$HOME/.local/bin/t3" --version
```

Then build, install and open it:

```sh
git clone https://github.com/mmcguffi/Quick-Chat.git
cd Quick-Chat
make open
```

That installs `Quick Chat.app` to `/Applications`, replacing any app of that name, such as shuaibird’s Quick Chat. Add `PREFIX="$HOME/Applications"` to install it for your account only.

## Check that it works

1. A small panel appears, with nothing new in the Dock. **Esc** hides it and **⇧⌘Space** brings it back.
2. Press **⌘K** and pick a model. Type a short message and press **Return**. A reply should appear within a few seconds.
3. Press **⌘N**. The chat is gone and the panel is empty.

To have it ready whenever you sign in, add Quick Chat in **System Settings → General → Login Items**.

## Update or remove

Run `git pull && make open` to update, or `make uninstall` to remove the app. Its recent chats, models and accounts stay in `~/Library/Application Support/Quick Chat` until you delete that folder.
