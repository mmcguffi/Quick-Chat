# Quick Chat

A small native macOS panel for temporary chats, powered by [T3 Code](https://github.com/pingdotgg/t3code)’s engine and inspired by [shuaibird’s Quick Chat](https://github.com/shuaibird/Quick-Chat), which brought back the chat bar from ChatGPT Classic. See [Credits and differences](#credits-and-differences).

It runs without a Dock icon. Use **⇧⌘Space** to open or hide it, **Esc** to hide it, and **⌘N** to start a fresh chat. Long messages wrap, and **⇧Return** adds a line. Misspelled words are underlined as you type, except in code, but nothing is corrected for you. Drag to highlight any part of a message, across lists, code and tables, then press **⌘C** to copy it or click **Quote** to reply to just that part.

While a reply is being written, the send button turns into a red stop button. Click it or press **⌘.** to end the reply and keep what has arrived. With nothing typed, **Return** or the ▶ button then resumes it.

You can keep typing while a reply is being written, as in T3 Code. **Return** steers the reply: your message is added to it and the model takes it into account. **⌘⇧Return** queues the message instead, to be sent once the reply is done. Queued messages wait above the message box, where **Send now** steers with one and **×** removes it. After a stopped reply they wait until you send them. **Return While Replying** in Settings swaps the two keys.

The message box shows Markdown as you type or paste it, like T3 Code’s: quotes get a bar, code blocks get a box with colored code, and marks such as `**` hide until the cursor is next to them. The text you send stays exactly as you wrote it. Inside a code block, **Return** adds a line, and **⌘Return** sends from anywhere.

While the model works, a line says what it is doing, such as **Searching the web**, **Reading notes.txt** or **Writing**.

Click the model button, press **⌘K**, or press **Tab** and then **Return** to choose the model and thinking level together. The list covers the Claude and Codex accounts that are enabled and signed in. From the keyboard, type to search, press **Return** to pick the model, then use the arrow keys for its thinking level. The left arrow goes from the models to the providers. You can switch models during a chat. Once a chat has started, the model button shrinks to an icon. Point at it, press **Tab** or open the sidebar to see the model and thinking level.

Models with a faster setting, such as Claude Opus 5.5, Claude Opus 5 and the GPT models, show **Fast Mode** under their thinking levels. Click it or press **⌘F** anywhere in the panel. A bolt on the model button shows that it is on. It starts off and is remembered for each model, because faster replies cost more: Claude takes them from your [usage credits](https://code.claude.com/docs/en/fast-mode), not your plan, and GPT models use up your plan sooner.

**Models and Accounts** in Settings, or the gear in the model list, opens T3’s own Providers page. Add providers, custom models and accounts there. Quick Chat keeps its own copy of these settings. It starts with the ones from T3 Code, if you have it, and later changes in either app don’t affect the other. Signing in or out of a provider such as Claude or Codex applies to your whole Mac.

Until you choose a model, Quick Chat uses a fast one: Claude Sonnet 5.5 on Low, or Claude Haiku 5.5 or GPT-6 Luna if Sonnet isn’t available. Replies appear as they are written, over the same live connection T3 Code uses. The local backend starts when you open the panel and stops when the chat resets.

Every shortcut here can be changed, including the one that opens Quick Chat. Press **⌘/** or open **Keyboard Shortcuts** in Settings, click a shortcut and type the new keys. A command can have several shortcuts or none. If another command already uses the keys, they move to the new one. The arrow button next to a changed shortcut brings back the original, and **Reset All** does so for all of them. Keys such as **Esc**, **Return** and **⌘C** are listed there too, but always work the same way.

Press **⌘,** to open Settings, or click the gear at the top of the sidebar (**⇧Tab**). **Settings…** is also in the menu, which opens from the Quick Chat icon in the menu bar or by right-clicking the panel. Settings has pages for general settings, models, chats and keyboard shortcuts, and a changed setting has a button that brings back its default. **When I Click Outside** sets what a click in another app does. By default Quick Chat stays on top of the other windows without the keyboard, and **⇧⌘Space** or a click on it brings the keyboard back. **Hide** puts it away instead. **Start New Chat** sets how long Quick Chat can stay hidden before it opens with a new chat, from one minute to two hours, or only when you press ⌘N. The default is 30 minutes. A running reply can finish first. The earlier chat moves to your recent ones, if you keep them.

**Keep Recent Chats** sets how many earlier chats you can reopen, up to 20. The default is **None**. Press **⇧Tab** to browse them in a sidebar: the arrow keys or **Tab** move through **New Chat**, the open chat and the recent ones, with a preview of each. **Return** opens one and **⌘⌫** deletes it permanently. **⇧Tab** or the button at the top of the sidebar closes it, and **Esc** hides Quick Chat. They are also under **Recent Chats** in the menu. You can continue them with any model. **Keep Each Chat For** sets how long after you last had it open a chat is deleted: 1, 2, 4, 8 or 12 hours, or 1, 2, 3, 5 or 7 days. The default is 1 day. Older ones also go as new ones replace them. Choosing fewer chats or a shorter time deletes the extras right away, and Settings asks first. The text of these chats and the paths of the files you shared are stored in `~/Library/Application Support/Quick Chat`. The files themselves and pasted pictures are not. The first message after reopening a chat sends its earlier messages to the chosen model as context.

### What a chat can do

A chat can search the web and read what you share with it. It can’t change files, run commands, or use your accounts and connectors, such as Gmail. It never asks you to approve anything, because there is nothing to approve.

To share something, drop or paste a file, folder or picture, or type its path, such as `~/Downloads/lease.pdf` or `ls ~/Projects`. It appears above your message before you send it, and **×** removes it. Chats can read text, pictures, PDFs, and Word and RTF files. They can also list a shared folder and read what is in it. What you share stays readable until the chat ends.

- **Broad folders show names only.** Sharing your home folder, for example, doesn’t share what is inside it.
- **Secrets are never read,** even in a folder you share. That covers places such as `.ssh`, `.env` files, keychains, private keys and browser data. The list can’t know every secret, so share a single file when in doubt.
- **Paths in quotes and code blocks don’t count,** so pasting someone else’s text doesn’t share your files.

When a request needs more, such as editing a file or sending an email, the chat says so and offers a button such as **Continue in T3 Code**. That moves the chat to T3 Code and sends your request again there, where it can be carried out. With another app as the usual one, the chat opens there instead.

These limits don’t rest on instructions to the model. The other tools are turned off when Claude Code and Codex start, and Quick Chat’s own reader checks every path. If a tool asks for permission anyway, the answer is always no. After an update to T3, Claude Code or Codex, `scripts/check.sh models` asks both models to break the limits and checks that they can’t. `scripts/check.sh` checks only the reading rules.

### Keep a chat in another app

To keep a chat for good, send it to T3 Code, ChatGPT, Claude or Cursor, if you have the app. Open the sidebar with **⇧Tab** and press **⌘T** to send the chat that is showing. **Move Chats To** in Settings sets which app that is, and T3 Code is the default. Right-click while the sidebar is open to pick another app just once. For the open chat, you can also say it: “move this to T3 Code”, “continue this in Claude”, or `/t3`, `/chatgpt`, `/claude` or `/cursor`. The text moves, along with the paths of files you shared. Pasted pictures don’t.

- **T3 Code:** The chat becomes a thread under **No project** that starts with the conversation so far and uses the model shown in Quick Chat. You can add your next message after `/t3`. Starting the thread uses one model reply, and the chat then leaves Quick Chat.
- **ChatGPT and Claude:** The chat opens with its separate messages and can be continued there. It appears with the Codex chats in ChatGPT and the Claude Code sessions in Claude, not with the chats from their websites.
- **Cursor:** The chat opens as a Markdown file, with a short message ready to send that asks Cursor to read it. Cursor’s links are too limited to hold a chat.

ChatGPT, Claude and Cursor don’t confirm that a chat arrived, so it also stays in your recent chats, if you keep them. Files for these apps are stored with the app’s own sessions or in `~/Library/Application Support/Quick Chat/Moved Chats`. Quick Chat doesn’t delete them.

Quick Chat uses T3’s command-line tool and your existing provider logins. It doesn’t need the T3 Code app. Each chat runs in its own local T3 backend and scratch workspace.

### What happens to a chat when it ends

Quick Chat deletes the chat’s workspace and T3’s database, along with the sessions that Claude Code and Codex saved for it on this Mac. It then checks that they are gone.

- **Nothing is forgotten.** A record of each chat, without its text, is written before the chat starts and goes only once every copy is gone. After a crash or a restart, Quick Chat finishes the job the next time it starts.
- **Changes are noticed.** If an update to Claude Code or Codex moves where chats are saved, or a copy can’t be deleted, Quick Chat says so and adds **Deletion Problem…** to its menu.
- **Other chats are safe.** Each chat has a random ID. Quick Chat only deletes files named after that ID or its sessions, and has Codex itself remove its own records. Files that merely mention a chat are reported, not deleted. T3 Code’s data is never touched.
- **Only Claude and Codex models are offered.** Other tools could keep copies that Quick Chat doesn’t know how to delete.

Backups made while a chat was open can still include it, and the model provider keeps what its own policy says. Recent chats, if you keep any, stay until they expire.

## Credits and differences

The idea goes back to the chat bar in OpenAI’s ChatGPT Classic app for Mac: press **⌥Space** anywhere and ask a quick question. shuaibird’s Quick Chat was inspired by that, and this app was inspired by shuaibird’s. It builds on two projects:

- **[Quick Chat](https://github.com/shuaibird/Quick-Chat) by shuaibird and its contributors** brings that chat bar to the new ChatGPT app. This project began as a fork of it and took its name and the idea of a small floating panel, one shortcut away in any app. The code has since been rewritten and none of theirs remains, but this app wouldn’t exist without it.
- **[T3 Code](https://github.com/pingdotgg/t3code) by T3 Tools** does the hard part. Its engine runs every chat here and connects to Claude and Codex, and its Providers page manages models and accounts. Much of how this app looks and works follows T3 Code too, including steering and queuing, the message box, the Markdown styles, Settings, and the Claude and Codex icons.

| | This Quick Chat | shuaibird’s Quick Chat | T3 Code |
| --- | --- | --- | --- |
| **Made for** | Quick, temporary questions | Quick ChatGPT chats | Coding with agents |
| **What it is** | A native Mac panel running T3’s engine | A Mac panel showing chatgpt.com | A full app for your computer or phone |
| **Models** | Claude and Codex models | What ChatGPT offers | Claude Code, Codex and more |
| **You need** | T3’s command-line tool and a Claude or Codex login | A ChatGPT account | A login for each provider you use |
| **Your chats** | Deleted when they end, unless you choose to keep recent ones for up to 7 days | Saved in your ChatGPT history | Saved as threads |
| **What it can do** | Search the web and read what you share | What ChatGPT’s website can, including voice and images | Edit files, run commands and work in your projects |

Choose shuaibird’s for ChatGPT itself, with your history and voice. Choose T3 Code for real work on files and projects. This one is for questions you don’t need to keep, and a chat that outgrows it can [move to T3 Code](#keep-a-chat-in-another-app).

Both Quick Chats install as `Quick Chat.app`, so keep them in different folders if you want both.

This is a separate project. It isn’t made or endorsed by shuaibird, T3 Tools or OpenAI.

## Install

See [INSTALL.md](INSTALL.md).

## License

[MIT](LICENSE), like shuaibird’s Quick Chat and T3 Code. [THIRD-PARTY.md](THIRD-PARTY.md) has the notice for what is borrowed from T3 Code.
