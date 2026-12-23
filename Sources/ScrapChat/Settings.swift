import AppKit
import SwiftUI

/// The values each setting can have.
@MainActor
enum SettingChoices {
    typealias Choice = (value: Int, name: String)

    static let clickOutside: [Choice] = [(0, "Stay on Top"), (1, "Hide")]
    static let followUp: [Choice] = [(0, "Steers the Reply"), (1, "Queues the Message")]
    static var idle: [Choice] {
        [(1, "1 Minute"), (5, "5 Minutes"), (10, "10 Minutes"), (15, "15 Minutes"), (30, "30 Minutes"), (60, "1 Hour"), (120, "2 Hours")]
            .map { ($0, "After \($1) Hidden") }
            + [(0, Shortcuts.shared.label(.newChat).map { "Only When I Press \($0)" } ?? "Only When I Choose New Chat")]
    }
    static let keepCount: [Choice] = [(0, "None"), (1, "Last Chat")]
        + [2, 3, 5, 10, KeptChat.limit].map { ($0, "Last \($0) Chats") }
    static let keepHours: [Choice] = KeptChat.keepHours.map { ($0, KeptChat.duration(hours: $0).capitalized) }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, models, chats, shortcuts

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .models: "Models"
        case .chats: "Chats"
        case .shortcuts: "Keyboard Shortcuts"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .models: "cpu"
        case .chats: "bubble.left.and.bubble.right"
        case .shortcuts: "keyboard"
        }
    }
}

/// The Settings window, laid out like T3 Code's: pages on the left, one setting per row on the right.
@MainActor
final class Settings: NSObject, NSWindowDelegate {
    @MainActor
    final class Navigation: ObservableObject {
        @Published var page = SettingsPage.general
    }

    private let chat: Chat
    private let navigation = Navigation()
    private var window: NSWindow?
    /// Opens T3's page for providers and accounts.
    var manageModels: () -> Void = {}
    /// Explains chats that may not be fully deleted.
    var reviewProblems: () -> Void = {}

    init(chat: Chat) { self.chat = chat }

    /// Goes to a page, or to the one that was open last.
    func open(_ page: SettingsPage? = nil) {
        if let page { navigation.page = page }
        chat.refreshSettings()
        if window == nil { window = create() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func create() -> NSWindow {
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
                                    styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        window.title = "scrap chat Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.105, alpha: 1)
        window.minSize = NSSize(width: 660, height: 420)
        let content = NSHostingView(rootView: SettingsView(
            chat: chat, navigation: navigation, manageModels: { [weak self] in self?.manageModels() },
            reviewProblems: { [weak self] in self?.reviewProblems() }))
        // The window sets its own limits.
        content.sizingOptions = []
        window.contentView = content
        window.delegate = self
        window.center()
        return window
    }

    // The shortcut that opens scrap chat is off while one is being typed, so leaving the window ends that.
    func windowDidResignKey(_ notification: Notification) { Shortcuts.shared.recording = false }
    func windowWillClose(_ notification: Notification) { Shortcuts.shared.recording = false }
    // Apps can be installed, and chats can expire, while the window is in the background.
    func windowDidBecomeKey(_ notification: Notification) { chat.refreshSettings() }
}

struct SettingsView: View {
    @ObservedObject var chat: Chat
    @ObservedObject var navigation: Settings.Navigation
    let manageModels: () -> Void
    let reviewProblems: () -> Void
    @ObservedObject private var shortcuts = Shortcuts.shared
    @ObservedObject private var updates = AppUpdates.shared
    /// A change that would delete chats, waiting for the user's answer.
    @State private var deletion: Deletion?

    private struct Deletion {
        let count: Int
        let apply: () -> Void
        var what: String { count == 1 ? "1 recent chat" : "\(count) recent chats" }
    }

    var body: some View {
        HStack(spacing: 0) {
            pages
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.page.title)
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .padding(.bottom, navigation.page == .shortcuts ? 0 : 12)
                if navigation.page == .shortcuts {
                    ShortcutsView(shortcuts: shortcuts)
                        .padding(.horizontal, 8)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            switch navigation.page {
                            case .general: general
                            case .models: models
                            case .chats: chats
                            case .shortcuts: EmptyView()
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // A new page starts at its top.
                    .id(navigation.page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(white: 0.105))
        .ignoresSafeArea()
        .alert(deletion.map { "Delete \($0.what)?" } ?? "", isPresented: Binding { deletion != nil } set: { if !$0 { deletion = nil } }) {
            Button("Delete", role: .destructive) { deletion?.apply(); deletion = nil }
            Button("Cancel", role: .cancel) { deletion = nil }
        } message: {
            Text("This can’t be undone.")
        }
    }

    private var pages: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { page in
                PageButton(page: page, selected: navigation.page == page) { navigation.page = page }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        // Clear of the window's own buttons.
        .padding(.top, 46)
        .padding(.bottom, 12)
        .frame(width: 196)
        .background(Color(white: 0.075))
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        SettingsCard("Window") {
            SettingRow("When I Click Outside",
                       "What a click in another app does. On top, scrap chat stays visible without the keyboard."
                           + (shortcuts.label(.toggle).map { " \($0) brings the keyboard back." } ?? ""),
                       reset: chat.hidesOnClickOutside ? { chat.hidesOnClickOutside = false } : nil) {
                ChoicePicker("When I Click Outside", SettingChoices.clickOutside, chat.hidesOnClickOutside ? 1 : 0) {
                    chat.hidesOnClickOutside = $0 == 1
                }
            }
            RowDivider()
            SettingRow("Show in Menu Bar",
                       "The icon at the top of the screen. Without it, "
                           + (shortcuts.label(.toggle).map { "press \($0) or " } ?? "")
                           + "open scrap chat from Applications.",
                       reset: chat.showsInMenuBar ? nil : { chat.showsInMenuBar = true }) {
                Toggle("Show in Menu Bar", isOn: $chat.showsInMenuBar)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
        SettingsCard("Chatting") {
            SettingRow("Start New Chat", "How long scrap chat can stay hidden before it opens with a new chat.",
                       reset: chat.idleMinutes != Chat.defaultIdleMinutes ? { chat.idleMinutes = Chat.defaultIdleMinutes } : nil) {
                ChoicePicker("Start New Chat", SettingChoices.idle, chat.idleMinutes) { chat.idleMinutes = $0 }
            }
            RowDivider()
            SettingRow("Return While Replying",
                       "Steering adds your message to the reply being written. Queuing sends it afterwards."
                           + (shortcuts.label(.sendOther).map { " \($0) does the opposite." } ?? ""),
                       reset: chat.followUp != .steer ? { chat.followUp = .steer } : nil) {
                ChoicePicker("Return While Replying", SettingChoices.followUp, chat.followUp == .steer ? 0 : 1) {
                    chat.followUp = $0 == 0 ? .steer : .queue
                }
            }
        }
        SettingsCard("Software Update") {
            SettingRow(AppVersion.text, updates.detail(for: chat),
                       // Beside a button that checks, it would be the same thing twice.
                       reset: updates.state.offersUpdate ? { Task { await updates.check() } } : nil,
                       resetSymbol: "arrow.clockwise", resetHint: "Check for an even newer version", canReset: updates.canCheck) {
                UpdateButton(chat: chat).textSelection(.disabled)
            }
            // For bug reports.
            .textSelection(.enabled)
        }
    }

    // MARK: Models

    @ViewBuilder private var models: some View {
        SettingsCard("Your next message uses") {
            SettingRow("Model", "Also on the button under the message box" + shortcuts.hint(.chooseModel) + ".",
                       reset: chat.model.isEmpty ? nil : { chat.model = "" }) {
                Picker("Model", selection: Binding { chat.selected.id } set: { chat.model = $0 }) {
                    ForEach(chat.providers) { provider in
                        Section(provider.name) {
                            ForEach(chat.models.filter { $0.provider == provider.id && (!$0.legacy || $0.id == chat.selected.id) }) {
                                Text($0.name).tag($0.id)
                            }
                        }
                    }
                }
                .settingsMenu()
            }
            if !chat.selected.efforts.isEmpty {
                RowDivider()
                SettingRow("Thinking Level", "Higher levels take longer and use more of your plan.",
                           reset: chat.effort != ModelCatalog.defaultEffort ? { chat.effort = ModelCatalog.defaultEffort } : nil) {
                    Picker("Thinking Level", selection: Binding { chat.selectedEffort?.id ?? "" } set: { chat.effort = $0 }) {
                        ForEach(chat.selected.efforts, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .settingsMenu()
                }
            }
            if chat.selected.speed != nil {
                RowDivider()
                SettingRow("Fast Mode", "Faster replies from \(chat.selected.name), at a higher cost. Remembered for each model.") {
                    Toggle("Fast Mode", isOn: Binding { chat.isFast } set: { if $0 != chat.isFast { chat.toggleFast() } })
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
            }
        }
        SettingsCard("Providers") {
            ForEach(chat.providers) { provider in
                let count = chat.models.filter { $0.provider == provider.id }.count
                HStack(spacing: 10) {
                    ProviderIcon(provider: provider.id, name: provider.name, size: 15)
                    Text(provider.name).font(.system(size: 13))
                    Spacer(minLength: 8)
                    Text(count == 1 ? "1 model" : "\(count) models").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
                .accessibilityElement(children: .combine)
                RowDivider()
            }
            SettingRow("Models and Accounts", "Add providers, custom models and accounts, or sign in, on T3’s own page.") {
                Button("Manage…", action: manageModels)
            }
        }
    }

    // MARK: Chats

    @ViewBuilder private var chats: some View {
        if !ChatFolder.problems().isEmpty {
            SettingsCard("Needs attention") {
                SettingRow("Deletion Problem", "An earlier chat may not be fully deleted.") {
                    Button("Review…", action: reviewProblems)
                }
            }
        }
        SettingsCard("Recent chats") {
            SettingRow("Keep Recent Chats",
                       "How many chats stay in the sidebar" + (shortcuts.label(.browse).map { " (\($0))" } ?? "") + ", counting the open one.",
                       reset: chat.keepCount != 0 ? { keep(count: 0) } : nil) {
                ChoicePicker("Keep Recent Chats", SettingChoices.keepCount, chat.keepCount) { keep(count: $0) }
            }
            RowDivider()
            SettingRow("Keep Each Chat For", "How long after you last had it open a chat is deleted.",
                       reset: chat.keepHours != KeptChat.defaultKeepHours ? { keep(hours: KeptChat.defaultKeepHours) } : nil) {
                ChoicePicker("Keep Each Chat For", SettingChoices.keepHours, chat.keepHours) { keep(hours: $0) }
            }
            .disabled(chat.keepCount == 0)
            .opacity(chat.keepCount == 0 ? 0.5 : 1)
            RowDivider()
            SettingRow("Delete Recent Chats", chat.recent.isEmpty ? "There are none right now."
                           : chat.recent.count == 1 ? "1 chat is kept on this Mac." : "\(chat.recent.count) chats are kept on this Mac.") {
                Button("Delete…") {
                    deletion = Deletion(count: chat.recent.count) { chat.deleteRecent() }
                }
                .disabled(chat.recent.isEmpty)
            }
        }
        if let app = chat.destination {
            SettingsCard("Keeping a chat for good") {
                SettingRow("Move Chats To", "The app that gets a chat"
                               + (shortcuts.label(.moveChat).map { " when you press \($0) in the sidebar" } ?? "") + ".",
                           reset: chat.usualApp != .t3 ? { chat.usualApp = .t3 } : nil) {
                    Picker("Move Chats To", selection: Binding { app } set: { chat.usualApp = $0 }) {
                        ForEach(chat.apps, id: \.self) { Text($0.name).tag($0) }
                    }
                    .settingsMenu()
                }
            }
        }
    }

    /// Asks first if this deletes chats.
    private func keep(count: Int? = nil, hours: Int? = nil) {
        let apply = {
            if let count { chat.keepCount = count }
            if let hours { chat.keepHours = hours }
        }
        let lost = chat.losses(count: count ?? chat.keepCount, hours: hours ?? chat.keepHours)
        if lost == 0 { apply() } else { deletion = Deletion(count: lost, apply: apply) }
    }
}

// MARK: Parts

private struct PageButton: View {
    let page: SettingsPage
    let selected: Bool
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: page.symbol).font(.system(size: 12)).frame(width: 18)
                Text(page.title).font(.system(size: 13, weight: selected ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(Color.white.opacity(selected ? 0.10 : hovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 2)
            VStack(spacing: 0) { content }
                .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.09)) }
        }
    }
}

private struct RowDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
}

/// A setting's name and what it does, with its control on the right. A changed one can go back to its default.
private struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    let reset: (() -> Void)?
    let resetSymbol: String
    let resetHint: String
    let canReset: Bool
    @ViewBuilder let control: Control

    init(_ title: String, _ detail: String, reset: (() -> Void)? = nil, resetSymbol: String = "arrow.counterclockwise",
         resetHint: String = "Reset to default", canReset: Bool = true, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.reset = reset
        self.resetSymbol = resetSymbol
        self.resetHint = resetHint
        self.canReset = canReset
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    if let reset {
                        Button(action: reset) {
                            Image(systemName: resetSymbol).font(.system(size: 10, weight: .semibold))
                                .frame(width: 18, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(!canReset)
                        .help(resetHint)
                        .accessibilityLabel("\(resetHint), \(title)")
                    }
                }
                .frame(height: 16)
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control.fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }
}

private struct ChoicePicker: View {
    let title: String
    let choices: [SettingChoices.Choice]
    let chosen: Int
    let choose: (Int) -> Void

    init(_ title: String, _ choices: [SettingChoices.Choice], _ chosen: Int, choose: @escaping (Int) -> Void) {
        self.title = title
        // A value set some other way still has to show.
        self.choices = choices.contains { $0.value == chosen } ? choices : choices + [(chosen, String(chosen))]
        self.chosen = chosen
        self.choose = choose
    }

    var body: some View {
        Picker(title, selection: Binding { chosen } set: { choose($0) }) {
            ForEach(choices, id: \.value) { Text($0.name).tag($0.value) }
        }
        .settingsMenu()
    }
}

private extension View {
    func settingsMenu() -> some View { pickerStyle(.menu).labelsHidden() }
}
