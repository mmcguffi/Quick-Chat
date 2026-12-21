# scrap chat

A small Mac panel for quick, temporary chats with Claude and Codex models. Press **⇧⌘Space** anywhere, ask, and get back to what you were doing. If a chat turns into something bigger, move it to T3 Code, ChatGPT, Claude or Cursor and carry on there.

<p align="center">
  <img src="docs/chat.png" width="620" alt="A scrap chat panel floating over the desktop, with a question about git and its answer">
</p>

- **Temporary:** a chat and its local files are deleted when it ends. You can choose to keep recent ones for up to 7 days.
- **Read-only:** chats can only search the web and read files you drop, paste or name. They can’t change files or run commands.

<p align="center">
  <img src="docs/sidebar.png" width="54%" alt="The sidebar of recent chats, with a preview of the selected one">
  <img src="docs/models.png" width="43.6%" alt="The model list, with thinking levels and Fast Mode beside it">
</p>

## Install

Point your agent to this page and it will install scrap chat for you:

> Install scrap chat from https://github.com/mmcguffi/scrap-chat

Or follow [INSTALL.md](INSTALL.md) yourself. You need macOS 14, Swift 6, T3’s command-line tool and a Claude or Codex login.

## Shortcuts

| Keys | |
| --- | --- |
| **⇧⌘Space** | Open or hide |
| **⌘N** | New chat |
| **⌘K** | Choose a model |
| **⇧Tab** | Recent chats |
| **⌘T** | Move the chat selected there to another app |
| **⌘.** | Stop the reply |
| **⌘⇧Return** | Queue a message during a reply (**Return** steers it) |
| **⌘,** | Settings |

You can change every shortcut above in Settings, along with the model, how long chats are kept, what a click outside does, and whether the icon shows in the menu bar.

<p align="center">
  <img src="docs/settings.png" width="49%" alt="The General page of Settings">
  <img src="docs/shortcuts.png" width="49%" alt="The Keyboard Shortcuts page of Settings, where a click on a shortcut changes it">
</p>

## Privacy

When a chat ends, scrap chat deletes its workspace and the sessions Claude Code and Codex saved for it, checks that they are gone, and tells you if anything is left. It never touches your other chats. Backups may still include a chat, and the model provider keeps what its own policy says.

## Credits

- **[shuaibird’s Quick Chat](https://github.com/shuaibird/Quick-Chat)** inspired this app, which began as a fork of it. It was itself inspired by the chat bar in OpenAI’s ChatGPT Classic. It puts ChatGPT’s website in a panel and keeps your chats in your ChatGPT history. This app runs Claude and Codex models, deletes chats by default, and shares none of its code.
- **[T3 Code](https://github.com/pingdotgg/t3code)** provides the engine that runs every chat, and much of the look. It is a full app for coding with agents. This one only answers quick questions.

This is a separate project, not made or endorsed by shuaibird, T3 Tools or OpenAI.

[MIT License](LICENSE) · [Third-party notices](THIRD-PARTY.md)
