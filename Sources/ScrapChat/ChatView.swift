import SwiftUI

private let hintColor = Color.white.opacity(0.38)

struct ChatView: View {
    @ObservedObject var chat: Chat
    /// Hints show the user's own shortcuts.
    @ObservedObject private var shortcuts = Shortcuts.shared
    @ObservedObject private var updates = AppUpdates.shared
    /// The update button was clicked since the sidebar opened, so the hint says how it went.
    @State private var usedUpdate = false
    @FocusState private var searching: Bool
    @State private var composerHandle = Composer.Handle()
    @State private var selection: Selection?

    /// Text highlighted in the conversation, with its first and last lines in the panel's coordinates.
    private struct Selection {
        let text: String
        let first: CGRect
        let last: CGRect
    }

    static let sidebarWidth: CGFloat = 200

    private let shape = RoundedRectangle(cornerRadius: Glass.radius, style: .continuous)
    private var previewing: Bool { chat.browsing && !chat.preview.isEmpty }
    /// The sidebar shows something other than the open chat.
    private var aside: Bool { previewing || chat.browsesNewChat }
    private var hasConversation: Bool { aside || !chat.messages.isEmpty || chat.error != nil }
    private var written: Bool {
        !chat.draftQuotes.isEmpty || !chat.draftFiles.isEmpty || !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var canSend: Bool { chat.moving == nil && written }
    /// Return resumes the stopped reply while nothing is typed.
    private var resumes: Bool { !written && chat.canResume }

    /// Once a chat has started, the model button is just an icon until it is of interest.
    private var namesModel: Bool {
        chat.messages.isEmpty || chat.overModelButton || chat.onModelButton || chat.picking || chat.browsing
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if chat.browsing {
                sidebar
                divider
            }
            main.frame(width: chat.pinnedWidth)
        }
        // The right and bottom edges stay put, so the sidebar slides out from behind the chat. The
        // sidebar arrives before the panel grows, and without the minimums this would be bigger than
        // the panel and AppKit would center it: the chat would jump right and down, then slide back.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottomTrailing)
        // Brighter than the system's text colors, which fade on clear glass over a white page.
        .foregroundStyle(.white, Color.white.opacity(0.62))
        .background(Graphite())
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.10)],
                               startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            // The click that brought the panel back may also have started highlighting text.
            DispatchQueue.main.async {
                let text = Self.panel?.firstResponder as? NSTextView
                if text == nil || text?.isEditable == true { claimFocus() }
            }
        }
        // At launch the panel becomes key before this view can hear about it.
        .onAppear {
            chat.focusMessage = { composerHandle.focus() }
            claimFocus()
        }
        .onChange(of: chat.onModelButton) { if chat.onModelButton { Self.panel?.makeFirstResponder(nil) } }
        .onChange(of: chat.picking) { claimFocus() }
        .onChange(of: chat.browsing) {
            usedUpdate = false
            claimFocus()
        }
        .onChange(of: searching) { if searching { selection = nil } }
        // A new chat is ready for typing, even if text was highlighted in the last one.
        .onChange(of: hasConversation) { if hasConversation { selection = nil } else { claimFocus() } }
        // Posted once the highlighting is finished, not while dragging.
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard let text = note.object as? NSTextView, text.window is ChatPanel else { return }
            DispatchQueue.main.async { selection = chat.browsing || chat.picking ? nil : Self.selection(in: text) }
        }
    }

    private var main: some View {
        // The composer keeps its place, so the model button stays under the pointer while choosing.
        VStack(spacing: 0) {
            if hasConversation {
                ZStack {
                    conversation
                        .opacity(chat.picking ? 0 : 1)
                        .allowsHitTesting(!chat.picking)
                        .accessibilityHidden(chat.picking)
                    if chat.picking { modelPicker }
                }
                hairline
            }
            if !chat.queued.isEmpty && !aside { queuedList }
            composer
                .opacity(chat.browsing ? 0.6 : 1)
                .disabled(chat.browsing)
            if chat.picking && !hasConversation {
                hairline
                modelPicker
            }
        }
        // While the panel is still growing, what doesn't fit yet is cut off at the far end.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: hasConversation ? .bottom : .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static var panel: NSWindow? { NSApp.windows.first { $0 is ChatPanel } }

    private func claimFocus() {
        selection = nil
        // Setting the same value again does nothing, so clear it and let the field settle first.
        searching = false
        DispatchQueue.main.async {
            if chat.picking { searching = true }
            else if chat.browsing { Self.panel?.makeFirstResponder(nil) }
            else { composerHandle.focus() }
        }
    }

    /// Only text being read can be quoted, not what is being typed.
    private static func selection(in view: NSTextView) -> Selection? {
        let range = view.selectedRange()
        guard !view.isEditable, !(view is ComposerView), range.length > 0, let window = view.window, window.firstResponder === view,
              let content = window.contentView else { return nil }
        let text = ((view as? MessageTextView)?.highlighted ?? (view.string as NSString).substring(with: range))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        func frame(of range: NSRange) -> CGRect {
            let onScreen = view.firstRect(forCharacterRange: range, actualRange: nil)
            return content.convert(window.convertFromScreen(onScreen), from: nil)
        }
        return Selection(text: text, first: frame(of: range),
                         last: frame(of: NSRange(location: NSMaxRange(range) - 1, length: 1)))
    }

    private func quote(_ text: String) {
        chat.quote(text)
        claimFocus()
    }

    private var hairline: some View {
        Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // The buttons leave no room for more, and the hint below says when there are none.
                Text("Chats").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                SidebarUpdateButton(chat: chat) { usedUpdate = true }
                HeaderButton(symbol: "gearshape", label: "Settings",
                             hint: "Open Settings\(shortcuts.hint(.settings))") { chat.openSettings?() }
                HeaderButton(symbol: "sidebar.left", label: "Close Sidebar",
                             hint: "Close the sidebar\(shortcuts.hint(.browse))") { chat.openClicked() }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.top, 8)
            if !chat.browsable.isEmpty { recentList }
            Text(usedUpdate || updates.failed ? updates.status(for: chat) : keepingHint)
                .font(.system(size: 11))
                .foregroundStyle(hintColor)
                .fixedSize(horizontal: false, vertical: true)
                // Two lines, so the list stays still when this changes.
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
                .padding(.horizontal, 18)
                .padding(.top, chat.browsable.isEmpty ? 4 : 8)
                .padding(.bottom, 10)
            if !chat.browsable.isEmpty {
                hairline
                // New Chat has no use for these. They stay in place, so nothing moves when it is selected.
                SidebarActions(chat: chat)
                    // A question is only about the chat it was asked for.
                    .id(chat.browsed)
                    .opacity(chat.browsesNewChat ? 0.75 : 1)
                    .disabled(chat.browsesNewChat)
            }
        }
        .frame(width: Self.sidebarWidth - 1)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.12))
    }

    private var movingHint: String { chat.moving?.progress ?? "" }
    private var keepingHint: String {
        if chat.keepCount == 0 {
            return shortcuts.label(.settings).map { "Press \($0) to turn on Keep Recent Chats." }
                ?? "Turn on Keep Recent Chats in Settings."
        }
        if chat.browsable.isEmpty { return "Your chats appear here." }
        return "Keeping your last \(chat.keepCount == 1 ? "chat" : "\(chat.keepCount) chats") for "
            + KeptChat.duration(hours: chat.keepHours) + "."
    }

    private var recentList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !chat.browsable.isEmpty {
                        NewChatRow(highlighted: chat.browsesNewChat) {
                            if chat.messages.isEmpty { chat.closeSidebar() } else { chat.reset() }
                        }
                        .disabled(chat.busy)
                        .id(Chat.newChat)
                    }
                    ForEach(chat.browsable) { kept in
                        let open = kept.id == chat.current
                        RecentRow(chat: kept, model: chat.models.first { $0.id == kept.model }, isOpen: open,
                                  highlighted: kept.id == chat.browsed) {
                            if open { chat.closeSidebar() } else { chat.reopen(kept) }
                        }
                        .disabled(chat.busy && !open)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dragsPanel()
            }
            // The open chat can be further down than what fits.
            .onChange(of: chat.browsed, initial: true) { if let id = chat.browsed { proxy.scrollTo(id) } }
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        let messages = aside ? chat.preview : chat.messages
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(messages) { message in
                        messageView(message, latest: message.id == messages.last?.id)
                    }
                    if chat.busy && !aside {
                        HStack(spacing: 8) {
                            ProviderIcon(provider: chat.answering.provider, name: chat.answering.providerName)
                            ShimmerText(text: chat.moving != nil ? movingHint : chat.stopping ? "Stopping" : chat.activity ?? (messages.last?.fromUser == false ? "Writing" : "Thinking"))
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if chat.needsFullApp, !chat.busy, !aside, chat.editingPrompt == nil { handoff }
                    if let error = chat.error, !aside || chat.browsesNewChat && chat.messages.isEmpty {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Color.clear.frame(height: 1).id("latest")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .dragsPanel()
                // Part of the scrolling content, so the button stays with its text.
                .overlay { GeometryReader { quoteButton(in: $0) } }
            }
            .coordinateSpace(.named("conversation"))
            .onChange(of: messages.last?.text) { proxy.scrollTo("latest", anchor: .bottom) }
            .onChange(of: chat.busy) { proxy.scrollTo("latest", anchor: .bottom) }
            .onChange(of: chat.needsFullApp) { proxy.scrollTo("latest", anchor: .bottom) }
            .onAppear { proxy.scrollTo("latest", anchor: .bottom) }
        }
    }

    /// Offers an app that can do what the chat can't.
    private var handoff: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("This needs more than scrap chat can do").font(.system(size: 13, weight: .medium))
                Text(chat.destination == nil ? "It can read what you share, but not change files, run commands or use your accounts."
                                             : "It can only read what you share.")
                    .font(.system(size: 12))
                    .foregroundStyle(hintColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let app = chat.destination {
                Button { chat.continueInApp() } label: {
                    Text("Continue in \(app.name)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.92), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(app == .t3 ? "Move this chat to T3 Code and send your last message there, where it can change files and run commands"
                                 : "Open this chat in \(app.name)")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    /// Above the highlighted text, or below it when there's no room.
    @ViewBuilder private func quoteButton(in content: GeometryProxy) -> some View {
        if let selection, chat.moving == nil {
            let size = CGSize(width: 76, height: 28)
            let origin = content.frame(in: .global).origin
            let scrolled = -content.frame(in: .named("conversation")).minY
            let above = selection.first.minY - origin.y - size.height - 5
            QuoteActionButton(title: "Quote", hint: "Quote this in your message") { quote(selection.text) }
                .frame(width: size.width, height: size.height)
                .background {
                    Capsule().fill(Color(white: 0.36))
                    Capsule().inset(by: 1).fill(Color(white: 0.20))
                }
                .overlay {
                    HStack(spacing: 5) {
                        Image(systemName: "text.quote")
                        Text("Quote")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                .offset(x: min(max(selection.first.midX - origin.x - size.width / 2, 8), content.size.width - size.width - 8),
                        y: above >= scrolled + 4 ? above : selection.last.maxY - origin.y + 5)
        }
    }

    @ViewBuilder private func messageView(_ message: Chat.Message, latest: Bool) -> some View {
        if message.fromUser {
            Prompt(message: message, latest: latest, canEdit: chat.canEditPrompt && chat.editingPrompt != message.id,
                   edit: aside ? nil : { chat.editPrompt(message.id) })
                .padding(.leading, 90)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            Reply(message: message, latest: latest)
        }
    }

    // MARK: Queued messages

    /// Messages waiting for the reply to finish, as in T3 Code.
    private var queuedList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(chat.queued) { message in
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(KeptChat.title(for: message.text, files: message.files))
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button("Send now") { chat.sendNow(message.id) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .help(chat.busy ? "Add this to the reply being written" : "Send this now")
                    .disabled(chat.editingPrompt != nil)
                    Button { chat.removeQueued(message.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Remove")
                    .help("Remove from the queue")
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Queued: \(KeptChat.title(for: message.text, files: message.files))")
            }
            if !chat.busy {
                Text("Held because the reply didn’t finish. Send it now, or remove it.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    // MARK: Composer

    private var draftQuotes: some View {
        let rowHeight: CGFloat = 44
        let spacing: CGFloat = 4
        let visible = CGFloat(min(chat.draftQuotes.count, 3))
        return ScrollView {
            VStack(spacing: spacing) {
                ForEach(chat.draftQuotes) { quote in
                    HStack(spacing: 8) {
                        Image(systemName: "text.quote")
                            .font(.system(size: 12, weight: .medium))
                            .accessibilityHidden(true)
                        Text(verbatim: quote.text)
                            .font(.system(size: 12))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("Quoted text: \(quote.text)")
                        RemoveQuoteButton { chat.removeQuote(quote) }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: rowHeight)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .dragsPanel()
        }
        .frame(height: visible * (rowHeight + spacing) - spacing)
        .padding(.horizontal, 8)
    }

    /// What the model can read once the message is sent. Shown while typing, so a path never opens anything unseen.
    private var draftFiles: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(chat.draftFiles) { file in FileChip(file: file) { chat.removeFile(file) } }
            }
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.never)
        .frame(height: 26)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                if chat.editingPrompt != nil {
                    HStack(spacing: 8) {
                        Text("Resending replaces this prompt and everything after it.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Cancel") { chat.cancelPromptEdit() }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .help("Cancel editing (Esc)")
                    }
                    .padding(.horizontal, 8)
                }
                if !chat.draftQuotes.isEmpty { draftQuotes }
                if !chat.draftFiles.isEmpty { draftFiles }
                Composer(text: $chat.draft, handle: composerHandle, onFocus: {
                    // AppKit can report this in the middle of a view update.
                    DispatchQueue.main.async {
                        selection = nil
                        if chat.picking, !searching { chat.closePicker() }
                    }
                }, onSend: { chat.send() }, onTab: { chat.onModelButton = true }, onAttach: { chat.attach(from: $0) })
                    .placeholder(aside ? (chat.moving != nil ? movingHint + "…" : chat.busy ? "Still replying." + (shortcuts.label(.browse).map { " Press \($0) to go back." } ?? "") : chat.browsesNewChat ? "Press Return to start a new chat…" : "Press Return to open this chat…")
                                     : chat.browsesOpenChat ? "Press Return to keep chatting…"
                                     : chat.busy && chat.moving == nil ? (chat.followUp == .steer ? "Steer this reply…" + (shortcuts.label(.sendOther).map { " \($0) queues instead" } ?? "")
                                                                                                : "Queue a follow-up…" + (shortcuts.label(.sendOther).map { " \($0) steers instead" } ?? ""))
                                     : chat.editingPrompt != nil ? "Edit prompt…"
                                     : !chat.draftQuotes.isEmpty ? "Add a message…"
                                     : chat.canResume ? "Press Return to resume, or write something new…"
                                     : hasConversation ? "Continue previous chat" + (shortcuts.label(.newChat).map { " or press \($0) to start a new chat" } ?? "…")
                                     : "Start a temporary chat…",
                                 // The whole message box is dimmed beside the sidebar.
                                 shown: chat.draft.isEmpty, color: chat.browsing ? Color.white.opacity(0.60) : hintColor)
                    .font(.system(size: 16))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                chat.draftGrowth = max(0, $0 - Composer.lineHeight)
            }

            HStack(spacing: 6) {
                Button { chat.picking ? chat.closePicker() : chat.openPicker() } label: {
                    HStack(spacing: 6) {
                        ProviderIcon(provider: chat.selected.provider, name: chat.selected.providerName, size: 13)
                        if namesModel {
                            Text(chat.selected.shortName).lineLimit(1)
                            if let effort = chat.selectedEffort {
                                Text(effort.label).foregroundStyle(.secondary)
                            }
                        }
                        // Fast replies cost more, so this always shows.
                        if chat.isFast { Image(systemName: "bolt.fill").font(.system(size: 9)) }
                        if namesModel {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(chat.picking ? 180 : 0))
                        }
                    }
                    .fixedSize()
                }
                .buttonStyle(Pill(active: chat.picking, focused: chat.onModelButton, compact: !namesModel))
                .animation(.easeOut(duration: 0.14), value: namesModel)
                .onHover { chat.overModelButton = $0 }
                .accessibilityLabel("Model and thinking level")
                .accessibilityValue([chat.selected.name, chat.selectedEffort?.label, chat.isFast ? "Fast" : nil].compactMap { $0 }.joined(separator: ", "))
                .help("Choose model and thinking level (\(shortcuts.label(.chooseModel).map { "\($0), or " } ?? "")Tab then ↩)")

                Spacer(minLength: 0)
                if chat.busy && chat.moving == nil && written {
                    Button { chat.send() } label: {
                        Image(systemName: chat.followUp == .steer ? "arrow.turn.down.right" : "text.append")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.black)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.92), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(chat.followUp == .steer ? "Steer" : "Queue")
                    .help(chat.followUp == .steer ? "Add this to the reply being written (↩)." + (shortcuts.label(.sendOther).map { " \($0) queues it instead." } ?? "")
                                                  : "Send this once the reply is done (↩)." + (shortcuts.label(.sendOther).map { " \($0) steers the reply with it instead." } ?? ""))
                }
                if chat.busy && chat.moving == nil {
                    Button { chat.stop() } label: {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(.white)
                            .frame(width: 10, height: 10)
                            .frame(width: 30, height: 30)
                            .background(Color(red: 0.90, green: 0.28, blue: 0.30), in: Circle())
                            .opacity(chat.stopping ? 0.5 : 1)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(chat.stopping ? "Stopping" : "Stop")
                    .help(chat.stopping ? "Stopping…" : "Stop this reply\(shortcuts.hint(.stop))")
                    .disabled(chat.stopping)
                } else {
                    Button {
                        // A second click on Stop lands here once the reply has ended.
                        if Date.now.timeIntervalSince(chat.stoppedAt) > 1 { chat.send() }
                    } label: {
                        Image(systemName: resumes ? "play.fill" : "arrow.up")
                            .font(.system(size: resumes ? 11 : 13, weight: .bold))
                            .foregroundStyle(canSend || resumes ? Color.black : .secondary)
                            .frame(width: 30, height: 30)
                            .background(canSend || resumes ? Color.white.opacity(0.92) : Color.primary.opacity(0.10), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(resumes ? "Resume" : chat.editingPrompt != nil ? "Resend prompt" : "Send")
                    .help(resumes ? "Resume the stopped reply (↩)" : chat.editingPrompt != nil ? "Resend this prompt (↩)" : "Send (↩)")
                    .disabled(!canSend && !resumes)
                }
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    // MARK: Model picker

    private var modelPicker: some View {
        HStack(spacing: 0) {
            providerStrip
            divider
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Search models", text: $chat.query, prompt: Text(" "))
                        .textFieldStyle(.plain)
                        .placeholder("Search models…", shown: chat.query.isEmpty)
                        .font(.system(size: 13))
                        .focused($searching)
                        .onSubmit { chat.confirm() }
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                hairline
                modelList
                limitNotice
            }
            divider
            effortList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1)
    }

    private var providerStrip: some View {
        VStack(spacing: 4) {
            stripButton(nil, label: "Favorites") {
                Image(systemName: "star.fill").font(.system(size: 13))
            }
            ForEach(chat.providers) { provider in
                stripButton(provider.id, label: provider.name) {
                    ProviderIcon(provider: provider.id, name: provider.name, size: 17)
                }
            }
            Spacer(minLength: 0)
            Button { chat.manageModels?() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .opacity(0.6)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Models and Accounts")
            .help("Add models, providers and accounts")
        }
        .padding(6)
        .frame(width: 48)
    }

    private func stripButton(_ provider: String?, label: String,
                             @ViewBuilder icon: () -> some View) -> some View {
        let active = chat.query.isEmpty && chat.provider == provider
        return Button { chat.browse(provider) } label: {
            icon()
                .opacity(active ? 1 : 0.6)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(active ? (chat.column == .providers ? 0.26 : 0.10) : 0),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
    }

    private var modelList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(chat.listed) { model in
                        modelRow(model).id(model.id)
                    }
                    if chat.hasOlder {
                        Button { chat.showsOlder.toggle() } label: {
                            HStack(spacing: 6) {
                                Text(chat.showsOlder ? "Show less" : "Show more")
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                                    .rotationEffect(.degrees(chat.showsOlder ? 180 : 0))
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if chat.listed.isEmpty {
                        Text(chat.query.isEmpty ? "No favorites yet" : "No models found")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.top, 32)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(6)
                .dragsPanel()
            }
            .onChange(of: chat.highlighted) {
                if let id = chat.highlighted { proxy.scrollTo(id) }
            }
            .onAppear { proxy.scrollTo(chat.selected.id) }
        }
    }

    private func modelRow(_ model: ChatModel) -> some View {
        ModelRow(model: model, selected: model.id == chat.selected.id, favorite: chat.favorites.contains(model.id),
                 highlighted: model.id == chat.highlighted, active: chat.column == .models,
                 choose: { chat.choose(model) }, toggleFavorite: { chat.toggleFavorite(model) })
    }

    @ViewBuilder private var limitNotice: some View {
        let model = chat.listed.first { $0.id == chat.highlighted } ?? chat.selected
        if let date = model.limitedUntil {
            hairline
            Text("\(model.providerName) limit resets \(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: 30)
        } else if !chat.unsupported.isEmpty {
            hairline
            Text("Not offered, as copies of chats could be kept: \(chat.unsupported.formatted(.list(type: .and)))")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }

    private var effortList: some View {
        VStack(spacing: 0) {
            effortRows
            if chat.selected.speed != nil {
                hairline
                fastRow.padding(6)
            }
        }
        .frame(width: 164)
        .background(Color.primary.opacity(0.04))
    }

    private var fastRow: some View {
        Button { chat.toggleFast() } label: {
            HStack(spacing: 8) {
                Image(systemName: chat.isFast ? "bolt.fill" : "bolt").font(.system(size: 11))
                Text("Fast Mode")
                    .font(.system(size: 13, weight: chat.isFast ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if chat.isFast {
                    Checkmark()
                } else {
                    Text(shortcuts.label(.toggleFast) ?? "").font(.system(size: 11)).foregroundStyle(hintColor)
                }
            }
            .modifier(PickerRow(highlighted: chat.isFast, active: false))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Fast Mode")
        .accessibilityAddTraits(chat.isFast ? .isSelected : [])
        .help("Quicker replies from \(chat.selected.name). "
              + (chat.selected.provider.hasPrefix("claude") ? "They are paid from your usage credits, not your Claude plan."
                                                            : "They use up your plan sooner.") + shortcuts.hint(.toggleFast))
    }

    private var effortRows: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(chat.selected.efforts, id: \.id) { effort in
                    effortRow(effort)
                }
                if chat.selected.efforts.isEmpty {
                    Text("No thinking levels")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 14)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            .dragsPanel()
        }
    }

    private func effortRow(_ effort: ChatModel.Effort) -> some View {
        let selected = effort.id == chat.selectedEffort?.id
        return Button { chat.effort = effort.id } label: {
            HStack(spacing: 8) {
                Text(effort.label)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if selected {
                    Checkmark()
                } else if effort.isDefault == true {
                    Text("Default").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .modifier(PickerRow(highlighted: selected, active: chat.column == .efforts))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(effort.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FileChip: View {
    let file: SharedFile
    var remove: (() -> Void)?

    private var symbol: String {
        guard let path = file.path else { return "photo" }
        let kind = try? URL(filePath: path).resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        return kind?.isDirectory == true ? "folder" : kind?.contentType?.conforms(to: .image) == true ? "photo" : "doc"
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(file.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200).fixedSize(horizontal: true, vertical: false)
            if file.namesOnly { Text("names only").foregroundStyle(.secondary) }
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Don’t share \(file.name)")
                .help("Don’t share this")
            }
        }
        .font(.system(size: 12))
        .padding(.leading, 9)
        .padding(.trailing, remove == nil ? 9 : 5)
        .frame(height: 26)
        .background(Color.primary.opacity(0.10), in: Capsule())
        .help((file.path.map(FileAccess.shorten) ?? file.name)
              + (file.namesOnly ? "\nThe chat sees the names in here, not what is inside them." : "\nThe chat can read this."))
        .accessibilityElement(children: .contain)
    }
}

private struct RemoveQuoteButton: View {
    let remove: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        let highlighted = enabled && hovered
        QuoteActionButton(title: "Remove quote", hint: "Remove quote", perform: remove)
            .frame(width: 26, height: 26)
            .overlay {
                ZStack {
                    Circle().fill(.white.opacity(highlighted ? 0.16 : 0))
                    Circle().strokeBorder(.white.opacity(highlighted ? 0.32 : 0.20))
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(highlighted ? 1 : 0.62))
                }
                .frame(width: 16, height: 16)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onHover { hovered = $0 }
    }
}

/// SwiftUI draws the label while AppKit handles clicks and the pointing-hand cursor.
private struct QuoteActionButton: NSViewRepresentable {
    let title: String
    let hint: String
    let perform: () -> Void

    func makeNSView(context: Context) -> Control { Control() }
    func updateNSView(_ view: Control, context: Context) {
        view.title = title
        view.toolTip = hint
        if view.isEnabled != context.environment.isEnabled {
            view.isEnabled = context.environment.isEnabled
            view.window?.invalidateCursorRects(for: view)
        }
        view.perform = perform
    }

    final class Control: NSButton {
        var perform: (() -> Void)?

        init() {
            super.init(frame: .zero)
            isBordered = false
            isTransparent = true
            refusesFirstResponder = true
            target = self
            action = #selector(invoke)
        }

        required init?(coder: NSCoder) { nil }

        override func resetCursorRects() {
            if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
        }

        @objc private func invoke() { perform?() }
    }
}

/// How every icon at the top of the sidebar looks.
struct HeaderIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .frame(width: 30, height: 26)
    }
}

/// An icon at the top of the sidebar.
struct HeaderButton: View {
    let symbol: String
    let label: String
    let hint: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HeaderIcon(symbol: symbol)
                .background(Color.primary.opacity(hovered ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
        .help(hint)
    }
}

/// What can be done with the chat selected in the sidebar. A click asks first, as it is easy to miss a row.
/// The keys don't, as nobody presses those by accident.
private struct SidebarActions: View {
    @ObservedObject var chat: Chat
    @ObservedObject private var shortcuts = Shortcuts.shared
    @State private var asking: Question?

    private enum Question {
        case move(Destination), delete

        var text: String {
            switch self {
            case .move(let app): "\(app.action)?"
            case .delete: "Delete this chat?"
            }
        }
        var answer: String {
            switch self {
            case .move(let app): app.confirms ? "Move" : "Continue"
            case .delete: "Delete"
            }
        }
    }

    private var canDelete: Bool { !(chat.busy && chat.browsesOpenChat) }

    var body: some View {
        VStack(spacing: 0) {
            if let asking {
                Text(asking.text)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .padding(.horizontal, 10)
                HStack(spacing: 6) {
                    Button("Cancel") { self.asking = nil }
                        .buttonStyle(AnswerButton())
                    Button(asking.answer) { confirm(asking) }
                        .buttonStyle(AnswerButton(deletes: asking.answer == "Delete"))
                        .disabled(!allowed(asking))
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
            } else {
                if let app = chat.destination {
                    SidebarAction(symbol: "arrow.up.right", title: app.action, keys: shortcuts.label(.moveChat)) { asking = .move(app) }
                        .help("\(app.action) to keep this chat\(shortcuts.hint(.moveChat)). Right-click for other apps.")
                        .disabled(chat.busy)
                }
                SidebarAction(symbol: "trash", title: "Delete Chat", keys: shortcuts.label(.deleteChat)) { asking = .delete }
                    .help("Delete the selected chat permanently\(shortcuts.hint(.deleteChat))")
                    .disabled(!canDelete)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func allowed(_ question: Question) -> Bool {
        switch question {
        case .move: !chat.busy
        case .delete: canDelete
        }
    }

    private func confirm(_ question: Question) {
        asking = nil
        switch question {
        case .move(let app): chat.moveBrowsed(to: app)
        case .delete: chat.deleteBrowsed()
        }
    }
}

private struct SidebarAction: View {
    let symbol: String
    let title: String
    let keys: String?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11)).frame(width: 14)
                Text(title).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 4)
                Text(keys ?? "").font(.system(size: 11)).foregroundStyle(hintColor)
            }
            .foregroundStyle(Color.white.opacity(hovered && enabled ? 1 : 0.8))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Color.primary.opacity(hovered && enabled ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
    }
}

/// Cancel, or going ahead, at the same width.
private struct AnswerButton: ButtonStyle {
    var deletes = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let lit = enabled && (hovered || configuration.isPressed)
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(deletes ? Color(red: 0.90, green: 0.28, blue: 0.30).opacity(lit ? 1 : 0.8) : Color.primary.opacity(lit ? 0.22 : 0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
    }
}

private struct NewChatRow: View {
    let highlighted: Bool
    let open: () -> Void
    @ObservedObject private var shortcuts = Shortcuts.shared

    var body: some View {
        Button(action: open) {
            HStack {
                Text("New Chat").font(.system(size: 13))
                Spacer(minLength: 4)
                Text(shortcuts.label(.newChat) ?? "").font(.system(size: 11)).foregroundStyle(hintColor)
            }
            .modifier(PickerRow(highlighted: highlighted, active: true, radius: Glass.radius - 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New Chat")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

private struct RecentRow: View {
    let chat: KeptChat
    let model: ChatModel?
    let isOpen: Bool
    let highlighted: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title).font(.system(size: 13))
                Text([model?.shortName, isOpen ? "Open" : chat.lastSent?.formatted(.relative(presentation: .named))]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(PickerRow(highlighted: highlighted, active: true, height: 46, radius: Glass.radius - 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chat.title)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

private struct Checkmark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .semibold))
            .accessibilityHidden(true)
    }
}

private struct Prompt: View {
    let message: Chat.Message
    let latest: Bool
    let canEdit: Bool
    let edit: (() -> Void)?
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            content
            if !message.text.isEmpty || edit != nil {
                HStack(spacing: 1) {
                    if !message.text.isEmpty {
                        CopyButton(text: message.text, label: "Copy prompt")
                    }
                    if let edit {
                        MessageActionButton(symbol: "pencil", label: "Edit prompt", hint: "Edit and resend this prompt", action: edit)
                            .disabled(!canEdit)
                    }
                }
                .padding(.trailing, 4)
                .opacity(latest || hovered ? 1 : 0)
                .allowsHitTesting(latest || hovered)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private var content: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let change = message.change {
                Text(change)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if message.steered {
                Label("Steer", systemImage: "arrow.turn.down.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("Sent while the reply above was being written, and added to it")
            }
            if !message.files.isEmpty {
                VStack(alignment: .trailing, spacing: 4) {
                    ForEach(message.files) { FileChip(file: $0) }
                }
            }
            if !message.text.isEmpty {
                MessageText(content: message.content, hugs: true)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

private struct Reply: View {
    let message: Chat.Message
    let latest: Bool
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MessageText(content: message.content)
            HStack(spacing: 4) {
                CopyButton(text: message.text, label: "Copy message")
                if let seconds = message.seconds {
                    Text((message.stopped ? "Stopped after " : "Worked for ") + (seconds < 60 ? "\(max(seconds, 1))s" : "\(seconds / 60)m \(seconds % 60)s"))
                        .font(.system(size: 12))
                        .foregroundStyle(hintColor)
                }
            }
            .padding(.leading, -6)
            .opacity(latest || hovered ? 1 : 0)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct ModelRow: View {
    let model: ChatModel
    let selected: Bool
    let favorite: Bool
    let highlighted: Bool
    let active: Bool
    let choose: () -> Void
    let toggleFavorite: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                ProviderIcon(provider: model.provider, name: model.providerName, size: 13)
                Text(model.shortName)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(model.limitedUntil == nil ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if selected { Checkmark() }
            }
            .padding(.trailing, 24)
            .modifier(PickerRow(highlighted: highlighted, active: active))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .trailing) {
            Button(action: toggleFavorite) {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    // Clear instead of hidden, so VoiceOver can always reach the star.
                    .foregroundStyle(favorite ? Color(red: 0.96, green: 0.73, blue: 0.26)
                                     : hovered || highlighted ? Color.white.opacity(0.55) : .clear)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 5)
            .accessibilityLabel((favorite ? "Remove " : "Add ") + model.name + (favorite ? " from favorites" : " to favorites"))
            .help(favorite ? "Remove from favorites" : "Add to favorites")
        }
        .onHover { hovered = $0 }
    }
}

/// A row is strongest in the column the arrow keys control.
private struct PickerRow: ViewModifier {
    let highlighted: Bool
    let active: Bool
    var height: CGFloat = 32
    var radius: CGFloat = 10
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(Color.primary.opacity(highlighted ? (active ? 0.16 : 0.07) : hovered ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// Clear smoked glass. The gray layer mutes the color of whatever shows through, and the tint
/// stays light so the panel never looks solid.
private struct Graphite: View {
    var body: some View {
        ZStack {
            Glass()
            Color(white: 0.5).opacity(0.55).blendMode(.saturation)
            Color(white: 0.07).opacity(0.15)
        }
    }
}

/// The panel's only surface. Masking the blur itself keeps its corners identical to the border's.
private struct Glass: NSViewRepresentable {
    static let radius: CGFloat = 26

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        // Continuous corners start curving about 1.53 radii from each corner.
        let inset = ceil(Self.radius * 1.53)
        let size = NSSize(width: inset * 2 + 1, height: inset * 2 + 1)
        let mask = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).path(in: rect).cgPath)
            context.fillPath()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        mask.resizingMode = .stretch
        view.maskImage = mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private extension View {
    /// macOS ignores the color of a text field's own prompt, which is too faint to read on clear glass.
    func placeholder(_ text: String, shown: Bool, color: Color = hintColor) -> some View {
        background(alignment: .leading) {
            if shown {
                Text(text).foregroundStyle(color).lineLimit(1).accessibilityHidden(true)
            }
        }
    }
}

private struct Pill: ButtonStyle {
    let active: Bool
    let focused: Bool
    /// Narrow enough to be a circle around a 13-point icon.
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, compact ? 6.5 : 11)
            .frame(height: 26)
            .background(Color.primary.opacity(configuration.isPressed || active || focused ? 0.18 : 0.10), in: Capsule())
            .clipShape(Capsule())
            .overlay { if focused { RoundedRectangle(cornerRadius: 13, style: .circular).strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5) } }
            .contentShape(Capsule())
    }
}
