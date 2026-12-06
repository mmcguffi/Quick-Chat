# Quick Chat

Quick Chat opens ChatGPT in a floating macOS panel. This fork of [shuaibird/Quick-Chat](https://github.com/shuaibird/Quick-Chat) adds a shortcut for starting a fresh Temporary Chat and keeps browser data in memory for the lifetime of the session.

## Install

Give your agent this prompt:

> Install Quick Chat from https://github.com/mmcguffi/Quick-Chat using its [installation guide](https://github.com/mmcguffi/Quick-Chat/blob/main/INSTALL.md). Enable it and confirm that ⇧⌘Space opens the panel and ⇧⌘N starts a Temporary Chat.

[INSTALL.md](INSTALL.md) covers building from this fork, updating an existing installation, and verifying the shortcuts. It also documents a build fallback for Command Line Tools installations with SwiftPM manifest errors.

For a manual install on macOS 14 or later with Swift 6 or later:

```sh
git clone https://github.com/mmcguffi/Quick-Chat.git
cd Quick-Chat
make install
open "/Applications/Quick Chat.app"
```

If Quick Chat is already installed, back it up before running `make install`. You can use `make install PREFIX="$HOME/Applications"` to install for the current user. Open the speech-bubble icon in the menu bar and enable **Quick Chat**.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⇧⌘Space | Show or hide Quick Chat from any app. Change the binding in the menu bar. |
| Esc or ⌘W | Hide the focused panel and keep the current chat open. |
| ⇧⌘N | Start a fresh Temporary Chat while the panel is focused. |
| ⌘F | Maximize or restore the floating panel. You can also double-click its title bar. |
| ⌘O | Reset the window size. |
| ⌘[ or ⌘] | Go back or forward within the panel. |

Drag the thin top strip or hold **⇧⌘** and drag inside the panel to move it. The panel is resizable and remembers its position and size. Quick Chat can run alongside the ChatGPT desktop app or on its own.

## Sign-in and privacy

- Quick Chat uses a private WebKit session. Quitting the app clears the session, including sign-in. **Sign Out of Quick Chat** clears website data from the menu bar.
- The panel opens at the Temporary Chat URL. Signing in can land you on the regular ChatGPT home screen. Press **⇧⌘N** and verify the **Temporary chat** heading before sending a message. [OpenAI Temporary Chat help](https://help.openai.com/en/articles/8914046-temporary-chat-in-chatgpt)
- Use a sign-in method enabled on your existing ChatGPT account. Google can block sign-in inside embedded browsers. macOS may ask for microphone or camera access when you use those features. [Google OAuth guidance](https://developers.google.com/identity/protocols/oauth2/web-server#authorization-errors-disallowed_useragent)
- The WebCrypto wrapping key is generated in memory for each private session. The fork uses a WebKit delegate method that may change with macOS releases.
- Optionally, **Disable Show Mini Shortcut** unbinds the official ChatGPT app's Mini shortcut. Quick Chat also unbinds Mini if the two shortcuts conflict, and restores the previous ChatGPT binding when you turn Quick Chat off or quit. The official ChatGPT app reads changes when it restarts.

Quick Chat is independent of OpenAI. Based on [shuaibird/Quick-Chat](https://github.com/shuaibird/Quick-Chat) and distributed under the [MIT license](LICENSE).
