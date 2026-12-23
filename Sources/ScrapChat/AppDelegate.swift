import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class ChatPanel: NSPanel, NSWindowDelegate {
    var minimumSize: NSSize = .zero
    var cancel: (() -> Void)?
    /// Runs a command whose shortcut was pressed. False lets the keys through.
    var perform: ((_ action: ShortcutAction, _ isRepeat: Bool) -> Bool)?
    var navigate: ((_ key: Int, _ shift: Bool, _ isRepeat: Bool) -> Bool)?
    /// Runs before any other key reaches what has the keyboard.
    var typing: (() -> Void)?
    var focusMoved: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // The hosting view can reset AppKit's minimum when it lays out the content.
        NSSize(width: max(frameSize.width, minimumSize.width), height: max(frameSize.height, minimumSize.height))
    }

    /// Whether macOS resizes the panel from here, along its edges and a bit more at its corners.
    func resizes(at point: NSPoint) -> Bool {
        let x = min(point.x, frame.width - point.x), y = min(point.y, frame.height - point.y)
        return min(x, y) < 3 || max(x, y) < 15
    }

    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let moved = super.makeFirstResponder(responder)
        if moved, firstResponder !== self { focusMoved?() }
        return moved
    }

    /// The mouse went down on the chat beside the sidebar. Until it moves or comes up, this can be a click or a drag.
    private var press: (event: NSEvent, place: NSPoint)?

    /// A click on the chat beside the sidebar opens it, and dragging there moves the panel.
    private func handlePress(_ event: NSEvent, in content: PanelContent) -> Bool {
        let place = convertPoint(toScreen: event.locationInWindow)
        switch event.type {
        case .leftMouseDown:
            press = content.isBrowsedChat(under: event) && !resizes(at: event.locationInWindow) ? (event, place) : nil
            if press != nil { makeKey() }
            return press != nil
        case .leftMouseDragged, .leftMouseUp:
            guard let press else { return false }
            let moved = hypot(place.x - press.place.x, place.y - press.place.y) > 3
            if event.type == .leftMouseUp {
                self.press = nil
                // macOS may already have moved the panel itself.
                if !moved, content.rootView.chat.browsing { content.rootView.chat.openClicked() }
            } else if moved {
                self.press = nil
                performDrag(with: press.event)
            }
            return true
        default: return false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if let content = contentView as? PanelContent, handlePress(event, in: content) { return }
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == kVK_Escape && modifiers.isEmpty {
                cancel?()
                return
            }
            if let action = Shortcuts.shared.action(for: event), perform?(action, event.isARepeat) == true { return }
            if modifiers.isSubset(of: .shift),
               navigate?(Int(event.keyCode), modifiers == .shift, event.isARepeat) == true { return }
            typing?()
        }
        super.sendEvent(event)
    }
}

/// SwiftUI ignores a menu set on its hosting view, so offer it wherever nothing has its own.
/// Text keeps its Copy and Paste menu.
final class PanelContent: NSHostingView<ChatView> {
    /// Shares files dropped anywhere on the panel with the chat.
    var onDrop: ((NSPasteboard) -> Bool)? {
        didSet { registerForDraggedTypes([.fileURL, .png, .tiff]) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Chat.canAttach(from: sender.draggingPasteboard) && !rootView.chat.browsing ? .copy : []
    }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { onDrop?(sender.draggingPasteboard) == true }

    override func menu(for event: NSEvent) -> NSMenu? { super.menu(for: event) ?? menu }

    /// Whether this is on the chat beside the sidebar. Control-click is for the menu.
    func isBrowsedChat(under event: NSEvent) -> Bool {
        let chat = rootView.chat
        guard chat.browsing, !event.modifierFlags.contains(.control) else { return false }
        let point = convert(event.locationInWindow, from: nil)
        // The main pane stays against the right edge as the panel animates.
        let mainWidth = chat.pinnedWidth ?? (bounds.width - ChatView.sidebarWidth)
        guard bounds.contains(point), point.x >= bounds.maxX - mainWidth else { return false }
        // Long chats can still be scrolled by their scroll bar.
        return !(hitTest(superview?.convert(event.locationInWindow, from: nil) ?? point) is NSScroller)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private struct Layout: Equatable {
        let height: CGFloat?
        let minimumHeight: CGFloat
        let sidebar: Bool
        let growth: CGFloat
    }

    private let minimumChatWidth: CGFloat = 450
    private let compactHeight: CGFloat = 92
    private let chat = Chat()
    private let modelSettings = ModelSettings()
    private lazy var settings = Settings(chat: chat)
    private let menu = NSMenu(title: "scrap chat")
    private var statusItem: NSStatusItem?
    private var panel: ChatPanel?
    private var closeButton: CloseButtonWindow?
    private var layoutObserver: AnyCancellable?
    private var iconObserver: AnyCancellable?
    private var outsideClicks: Any?
    /// Where the panel is heading while it animates.
    private var goal: NSRect?
    /// Counts the changes, as two of them can have the same goal.
    private var changes = 0
    private var sidebarWidth: CGFloat = 0
    private var growth: CGFloat = 0
    /// How far the panel moved left for the sidebar. Less than its width near the screen's edge.
    private var sidebarShift: CGFloat = 0
    private var hotkeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            // Leave the main queue first. Cleanup needs it while terminate waits for a reply.
            // Common modes include an open menu, which would otherwise hold up quitting.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0, inModes: [.common])
        }
        source.resume()
        terminationSignal = source

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let mainMenu = NSMenu()
        let item = NSMenuItem()
        item.submenu = edit
        mainMenu.addItem(item)
        NSApp.mainMenu = mainMenu

        chat.openSettings = { [weak self] in self?.openSettings() }
        chat.manageModels = { [weak self] in self?.manageModels() }
        settings.manageModels = { [weak self] in self?.manageModels() }
        settings.reviewProblems = { [weak self] in self?.showProblems() }
        modelSettings.onClose = { [weak self] changed in self?.chat.modelSettingsClosed(changed: changed) }

        menu.delegate = self
        // Start beside the system icons: menu bar managers such as Hidden Bar hide new icons on the left.
        // This is only a fallback, so ⌘-dragging the icon somewhere else is remembered.
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position Item-0": 0])
        let icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        icon.button?.image = NSImage(systemSymbolName: "ellipsis.bubble", accessibilityDescription: "scrap chat")
        icon.button?.toolTip = "scrap chat"
        icon.menu = menu
        statusItem = icon
        // Hiding it keeps its place for when it comes back.
        iconObserver = chat.$showsInMenuBar.sink { [weak self] in self?.statusItem?.isVisible = $0 }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let eventStatus = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue().toggle()
            }
            return noErr
        }, 1, &spec, context, &handler)
        Shortcuts.shared.onChange = { [weak self] in self?.registerHotkeys() }
        let failed = registerHotkeys()
        show()
        AppUpdates.shared.start()
        if eventStatus != noErr || !failed.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Couldn’t register \(failed.isEmpty ? "the shortcut" : failed.joined(separator: " or "))"
            alert.informativeText = "Free it in the other app, or choose another in Keyboard Shortcuts (⌘/)."
            if let panel { alert.beginSheetModal(for: panel) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await modelSettings.shutDown()
            await chat.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Sets up the shortcuts that open scrap chat from any app, and returns those another app has.
    @discardableResult
    private func registerHotkeys() -> [String] {
        for hotkey in hotkeys { UnregisterEventHotKey(hotkey) }
        hotkeys = []
        // Typing a new shortcut must reach the window instead.
        guard !Shortcuts.shared.recording else { return [] }
        var failed: [String] = []
        for (index, combo) in Shortcuts.shared.keys(.toggle).enumerated() {
            var hotkey: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(combo.code), combo.carbonModifiers,
                                             EventHotKeyID(signature: 0x51434854, id: UInt32(index + 1)),
                                             GetApplicationEventTarget(), 0, &hotkey)
            if status == noErr, let hotkey { hotkeys.append(hotkey) } else { failed.append(combo.label) }
        }
        Shortcuts.shared.problem = failed.isEmpty ? nil
            : "Another app is using \(failed.joined(separator: " and ")), so it can’t open scrap chat."
        return failed
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppUpdates.shared.cleanUp()
        for hotkey in hotkeys { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
    }

    private func toggle() {
        if panel?.isVisible == true && panel?.isKeyWindow == true { hide() }
        else { show() }
    }

    private func show() {
        if panel == nil {
            let window = ChatPanel(contentRect: NSRect(x: 0, y: 0, width: 530, height: compactHeight),
                                   styleMask: [.borderless, .resizable, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
            window.title = "scrap chat"
            // Always dark, like a private browser window, so it never looks like a regular chat.
            window.appearance = NSAppearance(named: .darkAqua)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.isFloatingPanel = true
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.isMovableByWindowBackground = true
            let content = PanelContent(rootView: ChatView(chat: chat))
            // The compact layout would otherwise cap the window height and block expansion.
            content.sizingOptions = []
            content.menu = menu
            content.onDrop = { [weak self] in self?.chat.attach(from: $0) == true }
            window.contentView = content
            window.minimumSize = NSSize(width: minimumChatWidth, height: compactHeight)
            window.delegate = window
            window.cancel = { [weak self] in
                guard let self else { return }
                // Hiding also closes the sidebar.
                if self.chat.picking { self.chat.closePicker() }
                else if self.chat.asking != nil { self.chat.cancelQuestion() }
                else if self.chat.editingPrompt != nil, !self.chat.browsing { self.chat.cancelPromptEdit() }
                else { self.hide() }
            }
            window.perform = { [weak self] action, isRepeat in self?.perform(action, isRepeat: isRepeat) ?? false }
            window.navigate = { [weak self] key, shift, isRepeat in
                guard let chat = self?.chat else { return false }
                if chat.browsing {
                    switch key {
                    // Holding the keys that opened it must not run through the list.
                    case kVK_Tab: if !isRepeat { chat.stepSidebar(shift ? -1 : 1) }
                    case kVK_DownArrow: chat.stepSidebar(1)
                    case kVK_UpArrow: chat.stepSidebar(-1)
                    // Neither opens the chat nor answers for it while there is a question.
                    case kVK_Return, kVK_ANSI_KeypadEnter: if chat.asking == nil { chat.openBrowsed() }
                    default: break
                    }
                    // Nothing can be typed until a chat is open.
                    return true
                }
                if !chat.picking, !shift {
                    let back = key == kVK_Tab
                    if chat.onModelButton, back || [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space, kVK_DownArrow, kVK_UpArrow].contains(key) {
                        if !isRepeat { back ? self?.leaveModelButton() : chat.openPicker() }
                        return true
                    }
                    // The message box has its own uses for Tab, such as indenting code.
                    if back, !(self?.panel?.firstResponder is ComposerView) {
                        if !isRepeat { chat.onModelButton = true }
                        return true
                    }
                }
                if shift, !chat.picking, [kVK_Return, kVK_ANSI_KeypadEnter].contains(key),
                   let composer = self?.panel?.firstResponder as? ComposerView {
                    composer.addLine()
                    return true
                }
                guard chat.picking, !shift else { return false }
                switch key {
                case kVK_DownArrow: chat.move(1)
                case kVK_UpArrow: chat.move(-1)
                case kVK_Tab:
                    if chat.column == .providers || !chat.switchColumn(to: .efforts) { _ = chat.switchColumn(to: .models) }
                // Holding Return to open this must not also pick a model.
                case kVK_Return, kVK_ANSI_KeypadEnter: return isRepeat
                // Left and right still move the cursor while there is search text to edit.
                case kVK_RightArrow:
                    return chat.query.isEmpty && chat.switchColumn(to: chat.column == .providers ? .models : .efforts)
                case kVK_LeftArrow:
                    if chat.column == .efforts { return chat.switchColumn(to: .models) }
                    return chat.query.isEmpty && chat.switchColumn(to: .providers)
                default: return false
                }
                return true
            }
            chat.onMoved = { [weak self] in self?.hide() }
            window.typing = { [weak self] in
                // Typing carries on with the message.
                if self?.chat.onModelButton == true { self?.leaveModelButton() }
            }
            window.focusMoved = { [weak self, weak window] in
                // AppKit can report this in the middle of a view update.
                DispatchQueue.main.async {
                    if let window, window.firstResponder !== window { self?.chat.onModelButton = false }
                }
            }
            window.center()
            panel = window
            closeButton = CloseButtonWindow(on: window, hint: { "Hide scrap chat\(Shortcuts.shared.hint(.hide))" }) { [weak self] in self?.hide() }
            chat.measuredWidth = { [weak self, weak window] in
                guard let self, let window else { return 0 }
                return (self.goal ?? window.frame).width - self.sidebarWidth
            }
            layoutObserver = chat.$messages.combineLatest(chat.$error, chat.$picking)
                .combineLatest(chat.$browsing, chat.$browsed, chat.$draftGrowth)
                .map { [compactHeight] content, browsing, browsed, growth in
                    let (messages, error, picking) = content
                    let hasConversation = !messages.isEmpty || error != nil || browsing && browsed != nil
                    return Layout(height: hasConversation ? 420 : picking ? 390 + growth : nil,
                                  minimumHeight: picking ? 360 : hasConversation ? 250 : browsing ? 160 : compactHeight,
                                  sidebar: browsing,
                                  growth: growth)
                }
                // The panel starts out compact, but there can already be something to show.
                .prepend(Layout(height: nil, minimumHeight: compactHeight, sidebar: false, growth: 0))
                .removeDuplicates()
                .dropFirst()
                // Let the new content appear first, so the panel never grows around the old one.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.arrange($0) }
        }
        chat.show()
        // A nonactivating panel takes the keyboard and returns it to the current app on hide.
        panel?.makeKeyAndOrderFront(nil)
        closeButton?.attach()
        guard outsideClicks == nil else { return }
        // Only sees clicks meant for other apps, so the panel and its menus don't count.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }
    }

    /// The other app takes the keyboard either way. Until hidden, the panel floats above its windows.
    private func clickedOutside() {
        guard chat.hidesOnClickOutside, let panel, panel.attachedSheet == nil,
              !panel.frame.contains(NSEvent.mouseLocation) else { return }
        hide()
    }

    /// What each shortcut does in the panel. Most ignore a held key, so it acts once.
    private func perform(_ action: ShortcutAction, isRepeat: Bool) -> Bool {
        switch action {
        case .toggle: return false
        case .newChat: chat.reset()
        case .hide: hide()
        case .chooseModel: toggleModelPicker()
        // The model button is out of use beside the sidebar.
        case .toggleFast: if !isRepeat, !chat.browsing { chat.toggleFast() }
        case .stop: chat.stop()
        case .send, .sendOther: if !isRepeat, !chat.browsing, !chat.picking { chat.send(other: action == .sendOther) }
        case .browse:
            // Holding the keys that opened it must not close it again.
            guard !isRepeat else { return true }
            if chat.browsing { chat.openClicked() } else {
                if chat.onModelButton { leaveModelButton() }
                chat.openSidebar()
            }
        case .moveChat: if !isRepeat { chat.moveBrowsed() }
        case .deleteChat:
            // Outside the sidebar, the keys edit the message.
            guard chat.browsing else { return false }
            // Holding the keys must not run through the whole list.
            if !isRepeat { chat.deleteBrowsed() }
        case .settings: if !isRepeat { openSettings() }
        case .shortcuts: if !isRepeat { openShortcuts() }
        }
        return true
    }

    @objc private func openSettings() {
        // The empty sidebar says to turn on keeping chats.
        let page: SettingsPage? = chat.browsing && chat.keepCount == 0 ? .chats : nil
        hide()
        settings.open(page)
    }

    private func openShortcuts() {
        hide()
        settings.open(.shortcuts)
    }

    private func leaveModelButton() {
        chat.onModelButton = false
        chat.focusMessage?()
    }

    /// Keeps the top edge in place for the transcript or model list, and the right edge for the sidebar.
    private func arrange(_ layout: Layout) {
        guard let window = panel else { return }
        var frame = goal ?? window.frame
        let available = window.screen?.visibleFrame ?? .infinite
        let minimumHeight = min(layout.minimumHeight + layout.growth, available.height)
        let height = layout.height.map { max(frame.height, min($0, available.height), minimumHeight) }
            ?? minimumHeight
        let typing = layout.growth != growth
        growth = layout.growth
        frame.origin.y = max(available.minY, frame.maxY - height)
        frame.size.height = height
        if layout.sidebar, sidebarWidth == 0 {
            sidebarWidth = ChatView.sidebarWidth
            sidebarShift = min(sidebarWidth, max(0, frame.minX - available.minX))
            frame.origin.x -= sidebarShift
            frame.size.width += sidebarWidth
        } else if !layout.sidebar, sidebarWidth > 0 {
            frame.origin.x += sidebarShift
            frame.size.width -= sidebarWidth
            sidebarWidth = 0
        }
        window.minimumSize = NSSize(width: minimumChatWidth + sidebarWidth, height: minimumHeight)
        // A new line of text needs its room right away.
        guard window.isVisible, goal != nil || !typing else {
            goal = nil
            chat.pinnedWidth = nil
            return window.setFrame(frame, display: true)
        }
        goal = frame
        changes += 1
        let change = changes
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A newer change has its own goal and finishes by itself.
                guard let self, self.changes == change else { return }
                self.goal = nil
                self.chat.pinnedWidth = nil
            }
        }
    }

    /// The menu bar icon and a right-click on the panel show this menu. It only has actions: settings have a window.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        if !ChatFolder.problems().isEmpty {
            add("Deletion Problem…", #selector(showProblems), to: menu)
            menu.addItem(.separator())
        }
        add("Open scrap chat", #selector(openPanel), to: menu, shortcut: .toggle)
        add("New Chat", #selector(startNewChat), to: menu, shortcut: .newChat).isEnabled = !chat.busy
        if chat.busy, chat.moving == nil { add("Stop Reply", #selector(stopReply), to: menu, shortcut: .stop).isEnabled = !chat.stopping }
        chat.findApps()
        if chat.browsing {
            for app in chat.apps {
                let usual = app == chat.destination
                let item = add(app.action, #selector(moveChat(_:)), to: menu, shortcut: usual ? .moveChat : nil)
                item.representedObject = app
                item.isEnabled = !chat.busy && chat.browsed != nil && !chat.browsesNewChat
            }
        }
        if !chat.recent.isEmpty {
            let recent = addSubmenu("Recent Chats", to: menu)
            for kept in chat.recent {
                let item = add(kept.title, #selector(reopenChat(_:)), to: recent)
                item.representedObject = kept
                item.isEnabled = !chat.busy
            }
            recent.addItem(.separator())
            add("Browse in Sidebar", #selector(browseChats), to: recent, shortcut: .browse)
        }
        menu.addItem(.separator())
        add("Settings…", #selector(openSettings), to: menu, shortcut: .settings)
        add("Quit scrap chat", #selector(NSApplication.terminate(_:)), to: menu).target = NSApp
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu, shortcut: ShortcutAction? = nil) -> NSMenuItem {
        let combo = shortcut.flatMap { Shortcuts.shared.keys($0).first { $0.menuKey != nil } }
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: combo?.menuKey ?? "")
        item.keyEquivalentModifierMask = combo?.flags ?? []
        item.target = self
        return item
    }

    private func addSubmenu(_ title: String, to menu: NSMenu) -> NSMenu {
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
        return submenu
    }

    @objc private func openPanel() { show() }

    @objc private func showProblems() {
        let problems = ChatFolder.problems()
        guard !problems.isEmpty else { return }
        hide()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = problems.count == 1 ? "A chat may not be fully deleted"
            : "\(problems.count) chats may not be fully deleted"
        // Several chats usually have the same problem.
        let reasons = problems.flatMap(\.reasons).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        alert.informativeText = reasons.prefix(6).joined(separator: "\n\n")
            + "\n\nAn update to one of these tools may have changed where it saves chats."
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Not Now")
        alert.addButton(withTitle: "Stop Warning")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: T3Session.removeLeftovers()
        case .alertThirdButtonReturn: for problem in problems { problem.folder.forget() }
        default: break
        }
    }

    @objc private func moveChat(_ sender: NSMenuItem) { chat.moveBrowsed(to: sender.representedObject as? Destination) }

    @objc private func stopReply() { chat.stop() }

    private func manageModels() {
        hide()
        modelSettings.open()
    }

    @objc private func startNewChat() {
        chat.reset()
        show()
    }

    private func toggleModelPicker() {
        if chat.picking { chat.closePicker() } else { chat.openPicker() }
    }

    @objc private func reopenChat(_ sender: NSMenuItem) {
        guard let kept = sender.representedObject as? KeptChat else { return }
        // Show first. An overdue reset would otherwise clear the chat being reopened.
        show()
        chat.reopen(kept)
    }

    @objc private func browseChats() {
        show()
        if !chat.browsing { chat.openSidebar() }
    }

    private func hide() {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        panel?.orderOut(nil)
        // Lets go of highlighted text, so the message box is ready next time.
        panel?.makeFirstResponder(nil)
        chat.hide()
    }
}
