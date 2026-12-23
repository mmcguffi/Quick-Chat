# Installing scrap chat

You need a Mac with macOS 14 or later and:

- **Swift 6**, from Xcode or the Xcode Command Line Tools (`xcode-select --install`).
- **T3’s command-line tool.** If you have the T3 Code app, open it once and it sets this up. Otherwise run `curl -fsSL https://t3.codes/install.sh | sh`.
- **A signed-in provider**, such as Claude or Codex. You can also sign in later from **Models and Accounts** in scrap chat’s Settings (**⌘,**).

To check the first two:

```sh
swift --version
"$HOME/.t3/bin/t3" --version || "$HOME/.local/bin/t3" --version
```

Then build, install and open it:

```sh
git clone https://github.com/mmcguffi/scrap-chat.git
cd scrap-chat
make open
```

That installs `scrap chat.app` to `/Applications`. Add `PREFIX="$HOME/Applications"` to install it for your account only.

## Check that it works

1. A small panel appears, with nothing new in the Dock. **Esc** hides it and **⇧⌘Space** brings it back.
2. Press **⌘K** and pick a model. Type a short message and press **Return**. A reply should appear within a few seconds.
3. Press **⌘N**. The chat is gone and the panel is empty.

To have it ready whenever you sign in, add scrap chat in **System Settings → General → Login Items**.

## Update or remove

This app used to be called Quick Chat. If you have that version, quit it and delete `Quick Chat.app` once scrap chat is installed. Your chats, settings and shortcuts move over the first time scrap chat opens.

Every change to `main` that passes its tests becomes the next [release](https://github.com/mmcguffi/scrap-chat/releases): 1, 2, 3 and so on. The version you have is under Software Update in Settings → General.

scrap chat checks for updates when it opens and once a day while it runs. To look again right away, click the round arrow at the top of the Recent Chats sidebar (**⇧Tab**), or go to Settings → General. When there is a new version, the arrow becomes a download icon, which shows and hides **Update to Version …**. Click that, or the same button in Settings, then **Restart to Update**. On Intel Macs, updating opens the release on GitHub instead.

To update from source, including on Intel Macs, run `git pull && make open`. To remove the app, run `make uninstall`. Its recent chats, models and accounts stay in `~/Library/Application Support/scrap chat` until you delete that folder.
