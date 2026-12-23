// See test.sh.
import AppKit
import Carbon.HIToolbox
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
let files = FileManager.default
let support = URL.applicationSupportDirectory.appending(path: "scrap chat")
var failures = 0

@MainActor func expect(_ what: String, _ passed: Bool, _ detail: Any = "") {
    print(passed ? "ok    " : "FAILED", what, passed ? "" : detail)
    if !passed { failures += 1 }
}
/// Lets the app work until something is true.
@MainActor func wait(_ seconds: Double = 5, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}
func made(_ name: String, hoursAgo: Double = 0, reply: String = "Fine.") -> KeptChat {
    KeptChat(id: UUID(), model: nil, effort: nil,
             lines: [.init(text: name, fromUser: true, change: nil, seconds: nil), .init(text: reply, fromUser: false, change: nil, seconds: 1)],
             lastUsed: Date(timeIntervalSinceNow: -hoursAgo * 3_600), fast: nil)
}

// MARK: Chats

@MainActor func checkKeptChats() throws {
    KeptChat.save([made("One"), made("Two")])
    let file = support.appending(path: "chats.json")
    expect("chats are saved", KeptChat.load().map(\.title) == ["One", "Two"])
    expect("only this account can read them", try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    expect("they stay out of backups", try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    KeptChat.save([])
    expect("keeping none removes the file", !files.fileExists(atPath: file.path))
    expect("lengths of time", [1, 8, 24, 168].map(KeptChat.duration) == ["1 hour", "8 hours", "1 day", "7 days"])
    expect("long titles are cut", KeptChat.title(for: String(repeating: "word ", count: 20)).count == 44)

    // From when it was a number of days.
    UserDefaults.standard.set(30, forKey: "keepDays")
    expect("the older setting becomes hours", KeptChat.savedKeepHours() == 168 && UserDefaults.standard.object(forKey: "keepDays") == nil)
    UserDefaults.standard.removeObject(forKey: "keepHours")
}

@MainActor func checkLimits() {
    KeptChat.save([made("Recent", hoursAgo: 1), made("Old", hoursAgo: 30)])
    UserDefaults.standard.set(5, forKey: "keepChats")
    UserDefaults.standard.set(24, forKey: "keepHours")
    let chat = Chat()
    func titles() -> [String] { chat.browsable.map(\.title) }
    expect("expired chats are gone at launch", titles() == ["Recent"] && KeptChat.load().count == 1, titles())
    chat.deleteRecent()

    for number in 1...6 { chat.reopen(made("Chat \(number)")); chat.reset() }
    expect("five are kept", titles() == ["Chat 6", "Chat 5", "Chat 4", "Chat 3", "Chat 2"], titles())
    chat.reopen(chat.recent[2])
    expect("the open chat is one of the five and stays in its place",
           titles() == ["Chat 6", "Chat 5", "Chat 4", "Chat 3", "Chat 2"] && chat.browsable[2].id == chat.current, titles())
    expect("on disk too", KeptChat.load().map(\.title) == titles())
    let sent = chat.browsable[2].lastSent
    expect("Settings counts what a lower limit deletes", chat.losses(count: 3, hours: 24) == 2 && chat.losses(count: 5, hours: 24) == 0)
    chat.reset()
    expect("closing it doesn't move it either", titles()[2] == "Chat 4" && chat.recent[2].lastSent == sent, titles())

    chat.draft = "Not sent yet"
    chat.openSidebar()
    expect("the sidebar opens on the new chat", chat.browsesNewChat && chat.preview.isEmpty)
    chat.openBrowsed()
    expect("Return goes back to it", !chat.browsing && chat.messages.isEmpty && chat.draft == "Not sent yet")
    chat.draft = ""

    chat.openSidebar()
    chat.stepSidebar(1)
    expect("the sidebar selects the last chat", chat.browsed == chat.recent[0].id)
    chat.stepSidebar(1)
    expect("then the one before it", chat.browsed == chat.recent[1].id)
    chat.deleteBrowsed()
    expect("and deletes it", titles() == ["Chat 6", "Chat 4", "Chat 3", "Chat 2"], titles())
    expect("then selects the one after it", chat.browsed == chat.recent[1].id)
    chat.openBrowsed()
    expect("Return opens the selected chat", chat.messages.first?.text == "Chat 4" && !chat.browsing)
    chat.openSidebar()
    expect("the sidebar opens on a chat that has started", chat.browsesOpenChat)
    chat.stepSidebar(1)
    expect("and moves on from its place", chat.browsed == chat.browsable[2].id)
    chat.closeSidebar()
    let unsent = chat.browsable[1].lastSent
    chat.draft = "More"
    chat.send()
    expect("sending a message moves its chat to the top", titles() == ["Chat 4", "Chat 6", "Chat 3", "Chat 2"], titles())
    expect("one that fails to send puts it back",
           wait { !chat.busy } && titles() == ["Chat 6", "Chat 4", "Chat 3", "Chat 2"] && KeptChat.load().map(\.title) == titles(), titles())
    expect("along with its time", KeptChat.load()[1].lastSent == unsent)
    chat.send()
    chat.openSidebar()
    chat.stepSidebar(1)
    chat.deleteBrowsed()
    expect("another can be deleted meanwhile", chat.busy && titles() == ["Chat 4", "Chat 3", "Chat 2"], titles())
    expect("and it still goes back above the same chats", wait { !chat.busy } && titles() == ["Chat 4", "Chat 3", "Chat 2"], titles())
    chat.closeSidebar()
    chat.reset()

    // There is no T3 here, so this can't be sent.
    let before = titles()
    chat.draft = "Hello"
    chat.send()
    chat.openSidebar()
    expect("the sidebar opens on the chat being sent", chat.browsesOpenChat)
    expect("sending ends without T3", wait(until: { !chat.busy }))
    expect("and says how to get it", chat.error?.contains("t3.codes/install.sh") == true, chat.error ?? "no error")
    expect("the message comes back", chat.draft == "Hello" && chat.messages.isEmpty)
    expect("and the sidebar stays on the new chat", chat.browsesNewChat)
    chat.closeSidebar()
    chat.reset()
    expect("and no chat was lost", titles() == before && KeptChat.load().count == before.count, titles())

    chat.keepCount = 1
    expect("a lower limit deletes the older ones", titles() == [before[0]], titles())
    chat.keepCount = 0
    expect("keeping none deletes them all", titles().isEmpty && KeptChat.load().isEmpty)
}

@MainActor func checkPromptEditing() {
    let original = made("First **prompt**")
    let kept = KeptChat(id: original.id, model: nil, effort: nil, lines: original.lines + made("Later prompt").lines)
    let chat = Chat()
    chat.reopen(kept)
    let messages = chat.messages
    guard let first = messages.first else { return expect("the chat reopened", false) }
    chat.draft = "Unsent draft"
    chat.editPrompt(first.id)
    expect("editing opens the original Markdown", chat.editingPrompt == first.id && chat.draft == first.text)
    expect("starting an edit leaves the conversation in place", chat.messages.map(\.id) == messages.map(\.id))
    chat.cancelPromptEdit()
    expect("cancel restores the unsent draft", chat.editingPrompt == nil && chat.draft == "Unsent draft")

    let later = messages[2]
    chat.editPrompt(later.id)
    chat.draft = "Changed prompt"
    chat.send()
    expect("resending retains only the chat before the edit", chat.messages.map(\.text) == ["First **prompt**", "Fine.", "Changed prompt"])
    expect("the unsent draft comes back when the edit is sent", chat.editingPrompt == nil && chat.draft == "Unsent draft")
    // The isolated test home has no T3, so the replacement cannot be dispatched.
    expect("a failed resend restores the original conversation", wait { !chat.busy } && chat.messages.map(\.id) == messages.map(\.id))
    expect("the failed edit can be retried", chat.editingPrompt == later.id && chat.draft == "Changed prompt")
    chat.cancelPromptEdit()
    expect("cancel after a failed send still restores the unsent draft", chat.draft == "Unsent draft")
}

@MainActor func checkQuotePreviews() {
    let kept = made("Earlier prompt")
    let chat = Chat()
    chat.reopen(kept)
    chat.draft = "Can you explain?"
    chat.quote("First line\n\nLast line")
    chat.quote("Remove me")
    guard let quote = chat.draftQuotes.last else { return expect("quoting creates a preview", false) }
    chat.removeQuote(quote)
    expect("quote previews leave typed text untouched", chat.draft == "Can you explain?" && chat.draftQuotes.count == 1)

    chat.editPrompt(chat.messages[0].id)
    expect("editing starts without unsent previews", chat.draftQuotes.isEmpty)
    chat.cancelPromptEdit()
    expect("canceling an edit restores previews", chat.draftQuotes.map(\.text) == ["First line\n\nLast line"])

    chat.send()
    expect("sending includes the complete quote as Markdown",
           chat.draftQuotes.isEmpty && chat.messages.last?.text == "Can you explain?\n\n> First line\n>\n> Last line")
    chat.quote("A queued quote")
    chat.send(other: chat.followUp == .steer)
    expect("a quote alone can be queued", chat.draftQuotes.isEmpty && chat.queued.first?.text == "> A queued quote")
    expect("a failed send restores the preview and typed text",
           wait { !chat.busy } && chat.draft == "Can you explain?" && chat.draftQuotes.map(\.text) == ["First line\n\nLast line"])
    if let queued = chat.queued.first {
        chat.sendNow(queued.id)
        expect("a failed queued send restores its preview",
               wait { !chat.busy } && chat.draftQuotes.map(\.text) == ["A queued quote", "First line\n\nLast line"])
    }
    chat.reset()
    expect("a new chat clears quote previews", chat.draftQuotes.isEmpty)
}

// MARK: Settings

@MainActor func checkShortcuts() {
    let shortcuts = Shortcuts()
    let all = ShortcutAction.allCases.flatMap(\.defaults)
    expect("no two commands share a shortcut", Set(all).count == all.count)
    expect("every default is allowed", all.allSatisfy { shortcuts.problem(with: $0) == nil })
    expect("Copy can't be taken", shortcuts.set(.newChat, at: 0, to: KeyCombo(kVK_ANSI_C, .command, "c")) != nil && !shortcuts.isCustom(.newChat))
    expect("nor a plain letter", shortcuts.set(.newChat, at: 0, to: KeyCombo(kVK_ANSI_J, [], "j")) != nil && !shortcuts.isCustom(.newChat))
    let note = shortcuts.set(.newChat, at: 0, to: KeyCombo(kVK_ANSI_K, .command, "k"))
    expect("a shortcut moves between commands", note == "Taken from Choose Model." && shortcuts.keys(.chooseModel).isEmpty, note ?? "")
    expect("and is remembered", Shortcuts().label(.newChat) == "⌘K")
    shortcuts.reset(.chooseModel)
    expect("resetting takes it back", shortcuts.label(.chooseModel) == "⌘K" && !shortcuts.keys(.newChat).contains(KeyCombo(kVK_ANSI_K, .command)))
    shortcuts.resetAll()
    expect("the defaults return", shortcuts.custom.isEmpty && Shortcuts().custom.isEmpty)
    let choices = SettingChoices.idle.map(\.value)
    expect("times are in order", choices.dropLast() == choices.dropLast().sorted()[...] && choices.last == 0, choices)
}

@MainActor func checkVersion() {
    func text(_ version: String, _ commit: String? = nil) -> String {
        AppVersion.describe(["CFBundleShortVersionString": version].merging(commit.map { [AppVersion.commitKey: $0] } ?? [:]) { $1 })
    }
    expect("a release", text("12") == "Version 12", text("12"))
    expect("changes after one", text("12", "abc1234") == "Version 12 + changes (abc1234)", text("12", "abc1234"))
    expect("no release yet", text("0") == "Development build" && AppVersion.describe([:]) == "Development build")
}

@MainActor func checkUpdateRelease() throws {
    let digest = "sha256:" + String(repeating: "a", count: 64)
    let data = Data("""
        {"tag_name":"v12","assets":[{"name":"scrap-chat-12.zip","digest":"\(digest)"}]}
        """.utf8)
    let release = try JSONDecoder().decode(AppRelease.self, from: data)
    let (url, checksum) = try release.archive(for: 12)
    expect("the stable release has a numbered, verified download",
           release.version == 12 && url.path == "/mmcguffi/scrap-chat/releases/download/v12/scrap-chat-12.zip" && checksum == digest)
    expect("an asset for another version is rejected", (try? release.archive(for: 13)) == nil)

    let chat = Chat()
    expect("an update can restart an empty chat", AppUpdates.restartBlock(chat) == nil)
    chat.draft = "Unsent"
    expect("but not one with a draft", AppUpdates.restartBlock(chat) != nil)
    chat.draft = ""

    let unsignedAsset = Data("""
        {"tag_name":"v13","assets":[{"name":"scrap-chat-13.zip","digest":null}]}
        """.utf8)
    let incomplete = try JSONDecoder().decode(AppRelease.self, from: unsignedAsset)
    expect("a release download needs a checksum", (try? incomplete.archive(for: 13)) == nil)
}

@MainActor func checkEarlierName() throws {
    let old = support.deletingLastPathComponent().appending(path: "Old"), new = old.deletingLastPathComponent().appending(path: "New")
    for folder in ["Old/Open Chats", "Old/T3", "Old/Moved Chats", "New/Open Chats", "New/T3"] {
        try files.createDirectory(at: old.deletingLastPathComponent().appending(path: folder), withIntermediateDirectories: true)
    }
    for (path, text) in [("Old/chats.json", "old"), ("Old/T3/a", "old"), ("Old/Open Chats/b", "old"), ("New/T3/a", "new")] {
        try Data(text.utf8).write(to: old.deletingLastPathComponent().appending(path: path))
    }
    EarlierName.moveFiles(from: old, to: new)
    func read(_ path: String) -> String? { try? String(contentsOf: old.deletingLastPathComponent().appending(path: path), encoding: .utf8) }
    expect("Quick Chat's chats move over", read("New/chats.json") == "old" && read("Old/chats.json") == nil)
    expect("an empty folder doesn't stop them", read("New/Open Chats/b") == "old")
    expect("nothing is replaced", read("New/T3/a") == "new" && read("Old/T3/a") == "old")
    expect("moved chats stay", files.fileExists(atPath: old.appending(path: "Moved Chats").path))
}

// MARK: Panel

@MainActor func checkPanel() throws {
    let chat = Chat()
    chat.reopen(made("Show me **code**", reply: "Here:\n\n```swift\nlet a = 1\n```\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n- One\n- [Two](https://example.com)"))
    let panel = ChatPanel(contentRect: NSRect(x: -6000, y: 300, width: 530, height: 420), styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let content = PanelContent(rootView: ChatView(chat: chat))
    content.sizingOptions = []
    panel.contentView = content
    var closed = 0
    let close = CloseButtonWindow(on: panel, hint: { "" }) { closed += 1; panel.orderOut(nil) }
    panel.orderBack(nil)
    close.attach()

    func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) } }
    expect("the message box is there", wait { !find(ComposerView.self, in: content).isEmpty })
    expect("and the reply", wait { find(MessageTextView.self, in: content).contains { $0.string.contains("let a = 1") } })
    chat.draft = "Typed text"
    expect("it shows the message being written", wait { find(ComposerView.self, in: content).first?.string == "Typed text" })

    // ChatView claims the composer asynchronously on appearance. Let that happen before selecting a reply.
    expect("the composer receives initial focus", wait { panel.firstResponder is ComposerView })
    if let reply = find(MessageTextView.self, in: content).first(where: { $0.string.hasPrefix("Here:") }) {
        expect("the reply can receive focus", panel.makeFirstResponder(reply) && panel.firstResponder === reply)
        reply.setSelectedRange(NSRange(location: 0, length: 5))
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: reply)
        func quoteButton() -> NSButton? { find(NSButton.self, in: content).first { $0.title == "Quote" } }
        expect("selecting reply text shows the Quote button", wait { quoteButton() != nil })
        if let button = quoteButton() {
            let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
            expect("the Quote button accepts mouse hits", button.hitTest(center) === button)
        }
        quoteButton()?.performClick(nil)
        expect("the Quote button attaches the selection", chat.draftQuotes.map(\.text) == ["Here:"])
        func removeButton() -> NSButton? { find(NSButton.self, in: content).first { $0.title == "Remove quote" } }
        expect("the quote preview has a remove button", wait { removeButton() != nil })
        removeButton()?.performClick(nil)
        expect("the remove button clears the quote and keeps the draft", chat.draftQuotes.isEmpty && chat.draft == "Typed text")

        func hit(_ point: NSPoint) -> NSView? { content.hitTest(reply.convert(point, to: nil)) }
        func pointer(_ point: NSPoint) -> NSCursor {
            NSCursor.crosshair.set()
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: reply.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            else { return .current }
            reply.mouseMoved(with: event)
            return .current
        }
        let onText = NSPoint(x: 10, y: 8), afterLine = NSPoint(x: 300, y: 8)
        expect("text can be highlighted", hit(onText) === reply && pointer(onText) == .iBeam, hit(onText) as Any)
        let onLink = NSPoint(x: 30, y: reply.bounds.maxY - 12)
        expect("links show a hand", hit(onLink) === reply && pointer(onLink) == .pointingHand)
        expect("the room after a line moves the panel", hit(afterLine) is DragView && pointer(afterLine) == .arrow, hit(afterLine) as Any)
        expect("so does the room after a list item", hit(NSPoint(x: 100, y: reply.bounds.maxY - 12)) is DragView)
        let edge = content.bounds.maxX, height = content.bounds.maxY - 60
        expect("and the hidden scroll bar", wait { content.hitTest(NSPoint(x: edge - 6, y: height)) is DragView })
        expect("the edge still resizes the panel", !(content.hitTest(NSPoint(x: edge - 1, y: height)) is DragView))

        func press(at point: NSPoint, _ modifiers: NSEvent.ModifierFlags, type: NSEvent.EventType = .leftMouseDown) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let beside = reply.convert(afterLine, to: nil), strip = NSPoint(x: edge - 6, y: height)
        content.menu = NSMenu(title: "scrap chat")
        expect("Control-click beside text opens the text's menu", hit(afterLine)?.menu(for: press(at: beside, .control)) != nil)
        expect("and elsewhere the panel's", content.hitTest(strip)?.menu(for: press(at: strip, .control)) === content.menu)
        content.menu = nil

        // Removing the quote gives the keyboard back to the message box.
        expect("the composer has the keyboard", wait { panel.firstResponder is ComposerView })
        // So does the panel coming to the front, a moment later. That must not end the highlighting below.
        _ = wait(0.3) { false }
        expect("the reply can be highlighted again", panel.makeFirstResponder(reply))
        reply.setSelectedRange(NSRange(location: 0, length: 2))
        // Highlighting follows the mouse until it comes up.
        NSApp.postEvent(press(at: beside, .shift, type: .leftMouseUp), atStart: false)
        hit(afterLine)?.mouseDown(with: press(at: beside, .shift))
        expect("Shift-click after a line highlights up to there", reply.highlighted == "Here:", reply.selectedRange())
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: reply)
        expect("the Quote button is back", wait { quoteButton() != nil })
        if let button = quoteButton() {
            let center = reply.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
            expect("text under the Quote button leaves its pointer alone", pointer(center) == .crosshair)
        }
        reply.setSelectedRange(NSRange(location: 0, length: 0))
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: reply)
        expect("and it goes away with the highlighting", wait { quoteButton() == nil })
    } else {
        expect("the reply has text to select", false)
    }

    func press(at point: NSPoint, _ modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .leftMouseDown) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                           timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click(at point: NSPoint) { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { panel.sendEvent(press(at: point, type: type)) } }

    // The panel's chat, with another to browse.
    let shown = chat.current, other = made("Another chat", reply: String(repeating: "A long reply.\n\n", count: 60))
    chat.keepCount = 5
    chat.reopen(other)
    let kept = KeptChat(id: shown, model: nil, effort: nil, lines: made("Show me code").lines)
    chat.reopen(kept)
    /// Clicks the message box once it is beside the sidebar.
    func clickChat() {
        expect("the composer moves beside the sidebar", wait {
            guard let composer = find(ComposerView.self, in: content).first else { return false }
            return !composer.isEditable && composer.convert(composer.bounds, to: nil).minX >= ChatView.sidebarWidth
        })
        if let composer = find(ComposerView.self, in: content).first {
            click(at: composer.convert(NSPoint(x: composer.bounds.midX, y: composer.bounds.midY), to: nil))
        }
    }
    func composerIsFocused() -> Bool {
        wait {
            guard let composer = find(ComposerView.self, in: content).first else { return false }
            return composer.isEditable && panel.firstResponder === composer
        }
    }

    chat.openSidebar()
    expect("the composer waits while browsing", wait { find(ComposerView.self, in: content).first?.isEditable == false })
    click(at: NSPoint(x: ChatView.sidebarWidth - 0.5, y: panel.frame.height / 2))
    expect("a click on the sidebar divider keeps it open", chat.browsing)
    clickChat()
    expect("a click in the chat closes the sidebar", !chat.browsing)
    expect("the composer gets the keyboard back", composerIsFocused())
    expect("the open chat and draft are ready to continue", chat.current == shown && chat.messages.count == 2 && chat.draft == "Typed text")

    chat.openSidebar()
    chat.stepSidebar(-1)
    expect("the sidebar previews another chat", chat.browsed == other.id && chat.current == shown)
    // These aren't sent to the panel, where they would wait for the mouse.
    let middle = NSPoint(x: panel.frame.width - 100, y: panel.frame.height / 2)
    expect("Control-click doesn't open it", !content.isBrowsedChat(under: press(at: middle, .control)) && chat.browsing)
    func scroller() -> NSScroller? {
        let view = find(NSScrollView.self, in: content).first { $0.convert($0.bounds, to: nil).contains(middle) }
        view?.scrollerStyle = .legacy
        view?.hasVerticalScroller = true
        return view?.verticalScroller
    }
    expect("nor does its scroll bar", wait {
        guard let bar = scroller(), bar.bounds.height > 0 else { return false }
        let point = bar.convert(NSPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: nil)
        return content.hitTest(point) is NSScroller && !content.isBrowsedChat(under: press(at: point))
    } && chat.browsing)
    // Counts drags instead of starting them, as the mouse isn't down.
    var drags = 0
    let performDrag = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.performDrag(with:)))!
    let count: @convention(block) (NSWindow, NSEvent) -> Void = { _, _ in drags += 1 }
    let original = method_setImplementation(performDrag, imp_implementationWithBlock(count))
    let away = NSPoint(x: middle.x - 40, y: middle.y + 10)
    for (type, point) in [(NSEvent.EventType.leftMouseDown, middle), (.leftMouseDragged, away), (.leftMouseDragged, middle), (.leftMouseUp, away)] {
        panel.sendEvent(press(at: point, type: type))
    }
    method_setImplementation(performDrag, original)
    expect("dragging it moves the panel and doesn't open it", drags == 1 && chat.browsing && chat.current == shown, drags)
    clickChat()
    expect("a click on that chat opens it", !chat.browsing && chat.current == other.id && chat.messages.first?.text == "Another chat")
    expect("ready for typing", composerIsFocused() && chat.draft == "Typed text")

    chat.openSidebar()
    chat.stepSidebar(-1)
    expect("the sidebar previews a new chat", chat.browsesNewChat)
    clickChat()
    expect("a click there starts it", !chat.browsing && chat.messages.isEmpty)
    expect("and keeps the draft and the chat it replaces", chat.draft == "Typed text" && chat.recent.contains { $0.id == other.id })

    chat.reopen(kept)
    chat.editPrompt(chat.messages[0].id)
    chat.openSidebar()
    chat.stepSidebar(-1)
    clickChat()
    expect("a click goes back to a prompt being edited", !chat.browsing && chat.current == shown && chat.editingPrompt != nil)
    chat.cancelPromptEdit()

    chat.keepCount = 0
    chat.openSidebar()
    chat.stepSidebar(-1)
    clickChat()
    expect("and to a chat that isn't kept", !chat.browsing && chat.current == shown && chat.messages.count == 2)

    func onCorner() -> Bool { abs(close.frame.midX - panel.frame.minX) < 1 && abs(close.frame.midY - panel.frame.maxY) < 1 }
    expect("the close button is on the corner", close.isVisible && onCorner(), close.frame)
    panel.setFrame(NSRect(x: -5000, y: 200, width: 730, height: 300), display: true)
    expect("and follows the panel", onCorner(), close.frame)
    expect("without taking the keyboard", !close.canBecomeKey)
    find(NSButton.self, in: close.contentView!).first?.performClick(nil)
    expect("a click hides both", closed == 1 && !panel.isVisible && !close.isVisible)
    expect("and keeps the chat", chat.messages.count == 2 && chat.draft == "Typed text")

    // Only clicks ask first.
    panel.orderFront(nil)
    panel.makeKey()
    chat.draft = ""
    chat.reopen(made("Keep me"))
    chat.reopen(made("Delete me"))
    chat.openSidebar()
    func press(x: CGFloat, bottom: CGFloat, quickly: Bool = false) {
        // The new layout has to be on screen before it can be clicked, and this isn't a double-click.
        _ = wait(quickly ? 0.1 : NSEvent.doubleClickInterval + 0.2) { false }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: bottom), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        _ = wait(0.2) { false }
    }
    func titles() -> [String] { chat.browsable.map(\.title) }
    let before = titles()
    expect("the open chat is selected", before.first == "Delete me" && chat.browsed == chat.current, before)
    press(x: 60, bottom: 19)
    expect("a click on Delete Chat asks first", titles() == before, titles())
    press(x: 60, bottom: 19)
    expect("Cancel keeps the chat", titles() == before, titles())
    press(x: 145, bottom: 19)
    press(x: 145, bottom: 19, quickly: true)
    expect("a double-click isn't an answer", titles() == before && chat.asking != nil, titles())
    chat.stepSidebar(1)
    expect("selecting another chat takes the question away", chat.asking == nil)
    chat.stepSidebar(-1)
    press(x: 60, bottom: 19)
    press(x: 145, bottom: 19)
    expect("Delete deletes it", titles() == Array(before.dropFirst()), titles())
    chat.deleteBrowsed()
    expect("the keys delete right away", titles() == Array(before.dropFirst(2)), titles())
    chat.closeSidebar()
    panel.orderOut(nil)
}

@MainActor func checkSettingsWindow() {
    let chat = Chat(), window = Settings(chat: chat).create()
    window.setFrameOrigin(NSPoint(x: -7000, y: 100))
    window.orderBack(nil)
    // Its background is a dark gray, so text and switches are what is bright.
    let content = window.contentView!
    func drawn() -> Bool {
        guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return false }
        content.cacheDisplay(in: content.bounds, to: image)
        return stride(from: 0, to: image.pixelsWide, by: 2).contains { x in
            stride(from: 0, to: image.pixelsHigh, by: 2).contains { (image.colorAt(x: x, y: $0)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.7 }
        }
    }
    expect("the Settings window opens and draws", wait { window.isVisible && drawn() })
    window.close()
}

@MainActor func checkPanelBounds() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
    guard let panel = app.windows.compactMap({ $0 as? ChatPanel }).first(where: \.isVisible),
          let content = panel.contentView as? PanelContent else {
        return expect("the resizable panel opens", false)
    }
    panel.orderOut(nil)
    defer { withExtendedLifetime(delegate) { panel.cancel?() } }
    let chat = content.rootView.chat
    // Exercise sizing without the hidden composer's focus callbacks closing the picker.
    panel.contentView = NSView()
    func resized(to proposal: NSSize) -> NSSize { panel.delegate?.windowWillResize?(panel, to: proposal) ?? proposal }
    func minimum() -> NSSize { resized(to: NSSize(width: 100, height: 50)) }
    let compact = minimum()
    func sizing() -> String { "minimum \(minimum()), actual \(panel.frame.size)" }
    expect("the empty panel has a compact minimum", compact.width == 450 && compact.height == 92)
    let roomy = NSSize(width: 900, height: 600)
    expect("the panel can be made larger", resized(to: roomy) == roomy)

    chat.openSidebar()
    expect("the empty sidebar has room for its controls",
           wait { minimum().height >= 160 && panel.frame.height >= minimum().height }, sizing())
    chat.closeSidebar()
    expect("closing the empty sidebar restores the compact size",
           wait { minimum().height == compact.height + chat.draftGrowth && panel.frame.height == minimum().height }, sizing())

    chat.openPicker()
    expect("the picker has room for its controls",
           wait { minimum().height == 360 + chat.draftGrowth && panel.frame.height >= minimum().height }, sizing())
    chat.closePicker()
    expect("closing the picker restores the compact size",
           wait { minimum().height == compact.height + chat.draftGrowth && panel.frame.height == minimum().height }, sizing())

    chat.reopen(made("Check panel sizing"))
    expect("the transcript has a taller minimum",
           wait { minimum().height == 250 + chat.draftGrowth && panel.frame.height >= minimum().height }, sizing())
    chat.openSidebar()
    expect("the sidebar keeps the chat area as wide", wait { minimum().width == compact.width + ChatView.sidebarWidth }, sizing())
    chat.closeSidebar()
    expect("closing the sidebar restores the chat width limit", wait { minimum().width == compact.width }, sizing())

    // The keys that open the sidebar close it on the chat they moved to.
    chat.keepCount = 5
    let first = chat.current, second = made("Another chat")
    chat.reopen(second)
    chat.draft = "Typed text"
    func toggle() { _ = panel.perform?(.browse, false) }
    func press(_ key: Int) { _ = panel.navigate?(key, false, false) }
    toggle()
    toggle()
    expect("closing the sidebar right away stays in the open chat", !chat.browsing && chat.current == second.id)
    toggle()
    press(kVK_DownArrow)
    expect("the arrows select another chat", chat.browsing && chat.browsed == first && chat.current == second.id)
    toggle()
    expect("closing the sidebar opens it and keeps the draft", !chat.browsing && chat.current == first && chat.draft == "Typed text")
    toggle()
    press(kVK_Tab)
    toggle()
    expect("closing it on New Chat starts one", !chat.browsing && chat.messages.isEmpty && chat.draft == "Typed text")
    expect("without losing or moving the others", chat.recent.map(\.id) == [second.id, first], chat.recent.map(\.title))
    chat.reopen(chat.recent[0])
    chat.editPrompt(chat.messages[0].id)
    toggle()
    press(kVK_DownArrow)
    toggle()
    expect("closing it goes back to a prompt being edited", !chat.browsing && chat.current == second.id && chat.editingPrompt != nil)
    chat.cancelPromptEdit()
}

guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
      support.resolvingSymlinksInPath().path.hasPrefix(URL(filePath: home).resolvingSymlinksInPath().path + "/") else {
    print("Run this with scripts/test.sh, which keeps it away from your own chats.")
    exit(2)
}
// An interrupted run can leave some.
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
NSApplication.shared.setActivationPolicy(.accessory)
do {
    try checkKeptChats()
    checkLimits()
    checkPromptEditing()
    checkQuotePreviews()
    checkShortcuts()
    checkVersion()
    try checkUpdateRelease()
    try checkEarlierName()
    try checkPanel()
    checkPanelBounds()
    checkSettingsWindow()
} catch {
    expect("the checks ran", false, error)
}
print(failures == 0 ? "All passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
