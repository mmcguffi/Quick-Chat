# Quick Chat

A small native macOS panel for temporary chats, powered by [T3 Code](https://github.com/pingdotgg/t3code)’s engine. It runs without a Dock icon. Use **⇧⌘Space** to open or hide it, **Esc** or a click outside it to hide it, and **⌘N** to start a fresh chat. Long messages wrap, and **⇧Return** adds a line. Drag to highlight any part of a message, across lists, code and tables, then press **⌘C** to copy it or click **Quote** to reply to just that part.

While a reply is being written, the send button turns into a red stop button. Click it or press **⌘.** to end the reply and keep what has arrived.

The message box shows Markdown as you type or paste it, like T3 Code’s: quotes get a bar, code blocks get a box with colored code, and marks such as `**` hide until the cursor is next to them. The text you send stays exactly as you wrote it. Inside a code block, **Return** adds a line, and **⌘Return** sends from anywhere.

Click the model button or press **⌘K** to choose the model and thinking level together. The list covers the Claude and Codex accounts that are enabled and signed in. From the keyboard, type to search, press **Return** to pick the model, then use the arrow keys for its thinking level. You can switch models during a chat.

Models with a faster setting, such as Claude Opus 5.5, Claude Opus 5 and the GPT models, show **Fast Mode** under their thinking levels. Click it or press **⌘F** anywhere in the panel. A bolt on the model button shows that it is on. It starts off and is remembered for each model, because faster replies cost more: Claude takes them from your [usage credits](https://code.claude.com/docs/en/fast-mode), not your plan, and GPT models use up your plan sooner.

**Models and Accounts…** in the menu, or the gear in the model list, opens T3’s own Providers page. Add providers, custom models and accounts there. Quick Chat keeps its own copy of these settings. It starts with the ones from T3 Code, if you have it, and later changes in either app don’t affect the other. Signing in or out of a provider such as Claude or Codex applies to your whole Mac.

Until you choose a model, Quick Chat uses a fast one: Claude Sonnet 5.5 on Low, or Claude Haiku 5.5 or GPT-6 Luna if Sonnet isn’t available. Replies appear as they are written, over the same live connection T3 Code uses. The local backend starts when you open the panel and stops when the chat resets.

Settings are in the Quick Chat icon in the menu bar. You can also right-click the panel or press **⌘,**. **Start New Chat** sets how long Quick Chat can stay hidden before it opens with a new chat, from one minute to two hours, or only when you press ⌘N. The default is 30 minutes. A running reply can finish first. The earlier chat moves to your recent ones, if you keep them.

**Keep Recent Chats** sets how many earlier chats you can reopen, up to 20. The default is **None**. Press **⇧Tab** to browse them in a sidebar: the arrow keys or **Tab** move through **New Chat**, the open chat and the recent ones, with a preview of each. **Return** opens one and **⌘⌫** deletes it permanently. **⇧Tab** or the button at the top of the sidebar closes it, and **Esc** hides Quick Chat. They are also under **Recent Chats** in the menu. You can continue them with any model. **Keep Each Chat For** sets how many days after you last had it open a chat is deleted, from 1 to 90. The default is 7. Older ones also go as new ones replace them. Choosing fewer chats or days deletes the extras right away. Only the text of these chats is stored, in `~/Library/Application Support/Quick Chat`. The first message after reopening a chat sends its earlier messages to the chosen model as context.

If the T3 Code app is installed, you can keep a chat for good by moving it there. Open the sidebar with **⇧Tab** and press **⌘T** to move the chat that is showing. To move the open chat, you can also just say it: “move this to T3 Code”, “make this permanent”, or `/t3` followed by your next message. The chat becomes a T3 Code thread under **No project**, which opens with the conversation so far and uses the model shown in Quick Chat. It then leaves Quick Chat. Only the text of the conversation moves, and starting the thread uses one model reply.

Quick Chat uses T3’s command-line tool and your existing provider logins. It doesn’t need the T3 Code app. Each chat runs in its own local T3 backend and empty scratch workspace.

### What happens to a chat when it ends

Quick Chat deletes the chat’s workspace and T3’s database, along with the sessions that Claude Code and Codex saved for it on this Mac. It then checks that they are gone.

- **Nothing is forgotten.** A record of each chat, without its text, is written before the chat starts and goes only once every copy is gone. After a crash or a restart, Quick Chat finishes the job the next time it starts.
- **Changes are noticed.** If an update to Claude Code or Codex moves where chats are saved, or a copy can’t be deleted, Quick Chat says so and adds **Deletion Problem…** to its menu.
- **Other chats are safe.** Each chat has a random ID. Quick Chat only deletes files named after that ID or its sessions, and has Codex itself remove its own records. Files that merely mention a chat are reported, not deleted. T3 Code’s data is never touched.
- **Only Claude and Codex models are offered.** Other tools could keep copies that Quick Chat doesn’t know how to delete.

Backups made while a chat was open can still include it, and the model provider keeps what its own policy says. Recent chats, if you keep any, stay until they expire.

## Install

See [INSTALL.md](INSTALL.md).

## License

[MIT](LICENSE). Quick Chat is a separate project from T3 Code and isn’t made by its team. [THIRD-PARTY.md](THIRD-PARTY.md) covers what it borrows.
