import Combine
import SwiftUI

@MainActor
final class Chat: ObservableObject {
    @MainActor struct Message: Identifiable {
        let id = UUID()
        var text: String
        let fromUser: Bool
        /// Such as "6.2 Sol → Opus 5.5", when this message went to a different model or level.
        var change: String?
        var seconds: Int?
        /// The user ended this reply early.
        var stopped = false
        var content = RichText.empty
        /// Sent while the reply above it was being written, and added to that reply.
        var steered = false
        /// What the user shared with it, including the paths it names.
        var files: [SharedFile] = []
    }

    /// What Return does while a reply is being written, as in T3 Code. ⌘⇧Return does the other.
    enum FollowUp: String { case steer, queue }

    struct Queued: Identifiable {
        let id = UUID()
        fileprivate let draft: Draft
        let files: [SharedFile]
        var text: String { draft.prompt }
    }

    enum PickerColumn { case providers, models, efforts }

    struct Provider: Identifiable, Hashable {
        let id: String
        let name: String
    }

    @Published private(set) var models: [ChatModel]
    @Published private(set) var favorites: [String] = []
    /// Providers that aren't offered because they could keep copies of chats.
    @Published private(set) var unsupported: [String] = []
    @Published private(set) var picking = false
    @Published private(set) var column = PickerColumn.models
    /// The keyboard is on the model button instead of in the message box.
    @Published var onModelButton = false
    /// The pointer is over the model button.
    @Published var overModelButton = false
    /// Puts the cursor in the message box.
    var focusMessage: (() -> Void)?
    /// The provider being browsed. Nil shows favorites.
    @Published private(set) var provider: String?
    @Published var showsOlder = false
    @Published var highlighted: String?
    @Published var query = "" {
        didSet {
            // Return writes the same text back, which must not undo an arrow-key choice.
            guard picking, query != oldValue else { return }
            column = .models
            highlighted = listed.first?.id
        }
    }
    @Published var draft = "" {
        didSet { if draft != oldValue { findMentions() } }
    }
    struct Quote: Identifiable {
        let id = UUID()
        let text: String

        var markdown: String {
            text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        }
    }
    @Published private(set) var draftQuotes: [Quote] = []
    /// What was dropped or pasted into the message being written.
    @Published private(set) var attached: [SharedFile] = []
    /// The files and folders whose paths the message has.
    @Published private(set) var mentioned: [SharedFile] = []
    /// Paths in the message that the user chose not to share.
    private var unshared: Set<String> = []
    /// What the model will be able to read once the message is sent.
    var draftFiles: [SharedFile] { attached + mentioned.filter { file in !attached.contains { $0.path == file.path } } }
    fileprivate struct Draft {
        let text: String
        var quotes: [Quote] = []
        let attached: [SharedFile]
        let unshared: Set<String>

        var prompt: String {
            ([text.trimmingCharacters(in: .whitespacesAndNewlines)] + quotes.map(\.markdown))
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }
    private struct PromptEdit {
        let id: Message.ID
        let original: Draft
    }
    @Published private var promptEdit: PromptEdit?
    var editingPrompt: Message.ID? { promptEdit?.id }
    var canEditPrompt: Bool { !busy && !browsing && !picking && moving == nil }
    private var currentDraft: Draft { Draft(text: draft, quotes: draftQuotes, attached: attached, unshared: unshared) }
    /// The last request needs an app that can do more than read.
    @Published private(set) var needsFullApp = false
    /// How much taller the message box is than a single line.
    @Published var draftGrowth: CGFloat = 0
    @Published private(set) var messages: [Message] = []
    @Published private(set) var busy = false
    @Published var followUp = FollowUp(rawValue: UserDefaults.standard.string(forKey: "followUp") ?? "") ?? .steer {
        didSet { UserDefaults.standard.set(followUp.rawValue, forKey: "followUp") }
    }
    /// Messages waiting for the reply to finish. They wait for the user once a reply is stopped.
    @Published private(set) var queued: [Queued] = []
    /// The stopped reply, which Return can resume while the message box is empty.
    @Published private(set) var resumable: String?
    var canResume: Bool { !busy && resumable != nil && moving == nil && promptEdit == nil }
    /// The user stopped the reply and T3 is ending it.
    @Published private(set) var stopping = false
    /// What the model is doing besides thinking or writing, such as "Searching the web".
    @Published private(set) var activity: String?
    private var activityEnd: Task<Void, Never>?
    @Published private(set) var error: String?
    /// The app that is being given a chat.
    @Published private(set) var moving: Destination?
    var onMoved: (() -> Void)?
    private var problems: AnyCancellable?
    @Published var model: String {
        didSet { UserDefaults.standard.set(model, forKey: "t3Model") }
    }
    @Published var effort = UserDefaults.standard.string(forKey: "t3Effort") ?? ModelCatalog.defaultEffort {
        didSet { UserDefaults.standard.set(effort, forKey: "t3Effort") }
    }
    /// The models set to answer faster. Kept for each one, since it can cost more.
    @Published private var fastModels = Set(UserDefaults.standard.stringArray(forKey: "fastModels") ?? []) {
        didSet { UserDefaults.standard.set(fastModels.sorted(), forKey: "fastModels") }
    }
    static let defaultIdleMinutes = 30
    @Published var idleMinutes = UserDefaults.standard.object(forKey: "t3IdleMinutes") as? Int ?? defaultIdleMinutes {
        didSet {
            UserDefaults.standard.set(idleMinutes, forKey: "t3IdleMinutes")
            scheduleReset()
        }
    }

    /// Whether a click in another app hides the panel. Otherwise it stays on top, without the keyboard.
    @Published var hidesOnClickOutside = UserDefaults.standard.bool(forKey: "hidesOnClickOutside") {
        didSet { UserDefaults.standard.set(hidesOnClickOutside, forKey: "hidesOnClickOutside") }
    }
    @Published var showsInMenuBar = UserDefaults.standard.object(forKey: "showsInMenuBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsInMenuBar, forKey: "showsInMenuBar") }
    }
    /// How many chats are kept, counting the open one.
    @Published var keepCount = min(max(UserDefaults.standard.integer(forKey: "keepChats"), 0), KeptChat.limit) {
        didSet {
            UserDefaults.standard.set(keepCount, forKey: "keepChats")
            save()
        }
    }
    /// How many hours an earlier chat is kept after it was last open.
    @Published var keepHours = max(KeptChat.savedKeepHours(), 1) {
        didSet {
            UserDefaults.standard.set(keepHours, forKey: "keepHours")
            trim()
        }
    }
    /// The app ⌘T moves a chat to. Any other is used only while this one is missing.
    @Published var usualApp = UserDefaults.standard.string(forKey: "moveTo").flatMap(Destination.init) ?? .t3 {
        didSet { UserDefaults.standard.set(usualApp.rawValue, forKey: "moveTo") }
    }
    /// The one last sent a message first. Includes the open chat, so it survives a crash or quitting.
    @Published private var kept: [KeptChat] = []
    private(set) var current = UUID()
    private var expiry: Task<Void, Never>?

    /// Whether the sidebar of recent chats is open.
    @Published private(set) var browsing = false {
        didSet {
            guard browsing != oldValue else { return }
            pinnedWidth = measuredWidth?()
            asking = nil
        }
    }
    /// The chat shown while browsing. Return opens it.
    @Published private(set) var browsed: KeptChat.ID? {
        // A question is only about the chat it was asked for.
        didSet { if browsed != oldValue { asking = nil } }
    }
    /// What a click in the sidebar wants to do with the selected chat, waiting for the user's answer.
    @Published private(set) var asking: SidebarQuestion?
    private var askedAt = Date.distantPast

    enum SidebarQuestion {
        case move(Destination), delete
    }
    private(set) var preview: [Message] = []
    /// Holds the chat's width still while the panel grows or shrinks around the sidebar.
    @Published var pinnedWidth: CGFloat?
    var measuredWidth: (() -> CGFloat)?
    var recent: [KeptChat] { kept.filter { $0.id != current } }
    /// The recent chats, with the open one in its place among them. Opening a chat doesn't move it.
    var browsable: [KeptChat] {
        guard let openChat else { return recent }
        // One more than the limit can be left until the open chat has a reply.
        var chats = Array(recent.prefix(max(keepCount - 1, 0)))
        chats.insert(openChat, at: min(place, chats.count))
        return chats
    }
    /// Where the open chat is among the kept ones. A new one goes first.
    private var place: Int { kept.firstIndex { $0.id == current } ?? 0 }
    /// Stands for the New Chat row above them, so there is always another row to move to.
    static let newChat = UUID()
    var browsesNewChat: Bool { browsing && browsed == Self.newChat }
    var browsesOpenChat: Bool { browsing && browsed == current }
    private var openChat: KeptChat? {
        guard !messages.isEmpty else { return nil }
        let lines = messages.map {
            KeptChat.Line(text: $0.text, fromUser: $0.fromUser, change: $0.change, seconds: $0.seconds,
                          stopped: $0.stopped ? true : nil, files: $0.files.isEmpty ? nil : $0.files.map(\.saved))
        }
        return KeptChat(id: current, model: lastUsed?.model.id, effort: lastUsed?.effort?.id, lines: lines,
                        lastUsed: .now, lastSent: kept.first { $0.id == current }?.lastSent ?? .now, fast: lastUsed?.fast)
    }

    private var session: T3Session?
    /// An edited prompt gets a fresh thread. Keep the original thread until the edit has been sent.
    private var sessionBeforeEdit: T3Session?
    /// The providers changed after the session started.
    private var outdated = false
    /// The apps chats can move to. Checked each time the sidebar or menu opens.
    @Published private(set) var apps: [Destination] = []
    var destination: Destination? { apps.contains(usualApp) ? usualApp : apps.first }
    var manageModels: (() -> Void)?
    var openSettings: (() -> Void)?
    /// The replies' text so far, and the task that brings it on screen.
    private var arrived: [Message.ID: String] = [:]
    private var writing: Task<Void, Never>?
    /// Ends the backend if T3 doesn't stop a reply in time.
    private var givingUp: Task<Void, Never>?
    /// When the last reply was stopped.
    private(set) var stoppedAt = Date.distantPast
    private var lastUsed: ModelChoice?
    private var hiddenAt: Date?
    private var timer: Task<Void, Never>?

    /// The saved choice, or the default while that model is unavailable.
    var selected: ChatModel {
        models.first { $0.id == model } ?? ModelCatalog.preferred(in: models)
    }
    /// The model working on the current reply, which can differ from the next one picked.
    var answering: ChatModel { lastUsed?.model ?? selected }
    var selectedEffort: ChatModel.Effort? { selected.effort(preferring: effort) }
    var isFast: Bool { selected.speed != nil && fastModels.contains(selected.id) }
    private var choice: ModelChoice { ModelChoice(model: selected, effort: selectedEffort, fast: isFast) }

    var providers: [Provider] {
        var found: [Provider] = []
        for model in models where !found.contains(where: { $0.id == model.provider }) {
            found.append(Provider(id: model.provider, name: model.providerName))
        }
        return found
    }

    /// Models for the chosen provider, or matches from every provider while searching.
    var listed: [ChatModel] {
        let words = query.lowercased().split(separator: " ")
        if !words.isEmpty {
            return models.filter { model in
                let text = "\(model.providerName) \(model.name) \(model.slug)".lowercased()
                return words.allSatisfy { text.contains($0) }
            }
        }
        guard let provider else { return favorites.compactMap { id in models.first { $0.id == id } } }
        let all = models.filter { $0.provider == provider }
        return all.filter { !$0.legacy } + (showsOlder ? all.filter(\.legacy) : [])
    }
    var hasOlder: Bool { query.isEmpty && models.contains { $0.provider == provider && $0.legacy } }

    init() {
        ModelCatalog.importFromT3Code()
        models = ModelCatalog.load()
        favorites = Self.savedFavorites()
        unsupported = ModelCatalog.unsupported()
        model = UserDefaults.standard.string(forKey: "t3Model") ?? ""
        // Earlier versions let the system save requests to the backend.
        URLCache.shared.removeAllCachedResponses()
        problems = NotificationCenter.default.publisher(for: ChatFolder.problemsChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.warnAboutProblems() }
        T3Session.removeLeftovers()
        kept = KeptChat.load()
        trim()
    }

    func openPicker() {
        closeSidebar()
        onModelButton = false
        if !outdated { session?.saveModels() }
        loadModels()
        query = ""
        column = .models
        browse(favorites.contains(selected.id) ? nil : selected.provider)
        picking = true
    }

    func closePicker() {
        picking = false
        query = ""
    }

    /// Settings and the menu have the details.
    private func warnAboutProblems() {
        guard messages.isEmpty, !busy else { return }
        error = ChatFolder.problems().isEmpty ? nil
            : "An earlier chat may not be fully deleted. See Chats in Settings\(Shortcuts.shared.hint(.settings)) for details."
    }

    /// Brings what the Settings window shows up to date.
    func refreshSettings() {
        loadModels()
        findApps()
    }

    private func loadModels() {
        models = ModelCatalog.load()
        favorites = Self.savedFavorites()
        unsupported = ModelCatalog.unsupported()
    }

    /// Picks up what changed in the settings window. A chat's backend only reads its providers when it starts.
    func modelSettingsClosed(changed: Bool) {
        loadModels()
        if changed || session?.isFresh == true {
            outdated = true
            if !busy { renewSession() }
        }
    }

    /// The next message gives the new backend the conversation so far.
    private func renewSession() {
        guard outdated else { return }
        close()
        warmUp()
    }

    /// The favorites saved with the providers, with the stars changed here.
    private static func savedFavorites() -> [String] {
        let changes = UserDefaults.standard.dictionary(forKey: "favoriteChanges") as? [String: Bool] ?? [:]
        let shared = ModelCatalog.favorites()
        let added = changes.filter { $0.value && !shared.contains($0.key) }.keys.sorted()
        return shared.filter { changes[$0] != false } + added
    }

    func toggleFavorite(_ model: ChatModel) {
        var changes = UserDefaults.standard.dictionary(forKey: "favoriteChanges") as? [String: Bool] ?? [:]
        let wanted = !favorites.contains(model.id)
        // Only differences are kept.
        changes[model.id] = ModelCatalog.favorites().contains(model.id) == wanted ? nil : wanted
        UserDefaults.standard.set(changes, forKey: "favoriteChanges")
        favorites = Self.savedFavorites()
    }

    func browse(_ provider: String?) {
        query = ""
        column = .models
        self.provider = provider
        showsOlder = selected.legacy && selected.provider == provider
        highlighted = listed.contains(selected) ? selected.id : listed.first?.id
    }

    /// Selects a model and leaves the picker open so its thinking level can be set too.
    func choose(_ model: ChatModel) {
        self.model = model.id
        highlighted = model.id
        column = model.efforts.isEmpty ? .models : .efforts
    }

    /// Return goes from the provider to its models, picks one, then accepts the thinking level.
    func confirm() {
        if column == .providers { return column = .models }
        guard column == .models, let model = listed.first(where: { $0.id == highlighted }) else {
            if column == .efforts { closePicker() }
            return
        }
        choose(model)
        if model.efforts.isEmpty { closePicker() }
    }

    func toggleFast() {
        guard selected.speed != nil else { return }
        fastModels.formSymmetricDifference([selected.id])
    }

    func move(_ step: Int) {
        switch column {
        case .providers:
            // Favorites come first and have no provider.
            let place = next(step, from: provider ?? "", in: [""] + providers.map(\.id)) ?? ""
            browse(place.isEmpty ? nil : place)
            column = .providers
        case .models:
            highlighted = next(step, from: highlighted, in: listed.map(\.id)) ?? highlighted
        case .efforts:
            effort = next(step, from: selectedEffort?.id, in: selected.efforts.map(\.id)) ?? effort
        }
    }

    private func next(_ step: Int, from id: String?, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let index = ids.firstIndex(where: { $0 == id }) else { return step > 0 ? ids.first : ids.last }
        return ids[min(max(index + step, 0), ids.count - 1)]
    }

    /// Moves between the provider, model and thinking columns. Returns false when there is nowhere to go.
    func switchColumn(to target: PickerColumn) -> Bool {
        guard column != target else { return false }
        if target == .efforts {
            guard let model = listed.first(where: { $0.id == highlighted }), !model.efforts.isEmpty else { return false }
            choose(model)
        } else {
            column = target
        }
        return true
    }

    func show() {
        resetIfExpired()
        hiddenAt = nil
        timer?.cancel()
        warmUp()
    }

    func hide() {
        closePicker()
        onModelButton = false
        // The button doesn't hear about the panel leaving the pointer.
        overModelButton = false
        closeSidebar()
        hiddenAt = Date()
        scheduleReset()
    }

    private func scheduleReset() {
        timer?.cancel()
        guard let hiddenAt, idleMinutes > 0 else { return }
        let remaining = hiddenAt.addingTimeInterval(Double(idleMinutes) * 60).timeIntervalSinceNow
        timer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, remaining)))
                self?.resetIfExpired()
            } catch {}
        }
    }

    private func resetIfExpired() {
        guard let hiddenAt, idleMinutes > 0, !busy,
              Date().timeIntervalSince(hiddenAt) >= Double(idleMinutes) * 60 else { return }
        reset()
    }

    func reset() {
        guard !busy else { return }
        closeSidebar()
        markUsed()
        startOver()
        trim()
        clearDraft()
    }

    private func clearDraft() {
        draft = ""
        draftQuotes = []
        attached = []
    }

    private func startOver() {
        endPromptEdit()
        replaceSession()
        queued = []
        current = UUID()
        messages = []
        lastUsed = nil
        error = nil
        needsFullApp = false
    }

    /// Reopens an earlier chat. The one it replaces is already saved.
    func reopen(_ chat: KeptChat) {
        guard !busy else { return }
        endPromptEdit()
        replaceSession()
        queued = []
        closePicker()
        markUsed()
        current = chat.id
        messages = browsing && browsed == chat.id ? preview : Self.messages(in: chat)
        closeSidebar()
        lastUsed = models.first { $0.id == chat.model }.map { model in
            ModelChoice(model: model, effort: model.efforts.first { $0.id == chat.effort }, fast: chat.fast == true)
        }
        error = nil
        needsFullApp = false
        save()
    }

    private static func messages(in chat: KeptChat) -> [Message] {
        chat.lines.map {
            Message(text: $0.text, fromUser: $0.fromUser, change: $0.change, seconds: $0.seconds,
                    stopped: $0.stopped == true, content: RichText($0.text, typed: $0.fromUser),
                    files: ($0.files ?? []).map(SharedFile.init(saved:)))
        }
    }

    func deleteRecent() {
        kept.removeAll { $0.id != current }
        trim()
    }

    // MARK: Sidebar

    func openSidebar() {
        closePicker()
        selectCurrent()
        findApps()
        browsing = true
    }

    func findApps() {
        let found = Destination.installed
        if found != apps { apps = found }
    }

    func closeSidebar() {
        guard browsing else { return }
        browsing = false
        select(nil)
    }

    /// Wraps around at either end.
    func stepSidebar(_ step: Int) {
        let chats = browsable
        guard !chats.isEmpty else { return }
        let rows = [nil] + chats
        let index = rows.firstIndex { $0?.id == browsed } ?? 0
        if let chat = rows[(index + step + rows.count) % rows.count] {
            select(chat)
        } else {
            selectNewChat()
        }
    }

    /// Opens the selected chat. With no other chat to open, this only closes the sidebar.
    func openBrowsed() {
        if browsesNewChat, !messages.isEmpty, !busy { return reset() }
        if !busy, let chat = recent.first(where: { $0.id == browsed }) { reopen(chat) } else { closeSidebar() }
    }

    /// For a click on the selected chat, and for closing the sidebar on it. Like Return, but these are easier to do
    /// by accident, so they go back to the open chat if that would lose something there, and they keep the draft.
    func openClicked() {
        guard !busy, queued.isEmpty, promptEdit == nil else { return closeSidebar() }
        guard browsesNewChat, !messages.isEmpty else { return openBrowsed() }
        guard keepCount > 0 else { return closeSidebar() }
        let unsent = currentDraft
        reset()
        restoreDraft(unsent)
    }

    /// Deletes the selected chat for good and moves on to the one after it.
    func deleteBrowsed() {
        if let browsed { delete(browsed) }
    }

    func ask(_ question: SidebarQuestion) {
        asking = question
        askedAt = Date()
    }

    func cancelQuestion() { asking = nil }

    func confirmQuestion() {
        // The answers appear under the pointer, so the second half of a double-click isn't one.
        guard let question = asking, Date().timeIntervalSince(askedAt) > NSEvent.doubleClickInterval else { return }
        asking = nil
        switch question {
        case .move(let app): moveBrowsed(to: app)
        case .delete: deleteBrowsed()
        }
    }

    private func delete(_ id: KeptChat.ID) {
        guard let index = browsable.firstIndex(where: { $0.id == id }), !(busy && id == current) else { return }
        kept.removeAll { $0.id == id }
        if id == current { startOver() }
        let left = browsable
        if browsed == id { select(left.isEmpty ? nil : left[min(index, left.count - 1)]) }
        trim()
    }

    private func select(_ chat: KeptChat?) {
        // The open chat is already on screen, and a reply may still be arriving in it.
        preview = chat.map { $0.id == current ? [] : Self.messages(in: $0) } ?? []
        browsed = chat?.id
    }

    /// An empty chat stays in place, rather than giving way to the last one.
    private func selectCurrent() {
        if messages.isEmpty, !browsable.isEmpty { selectNewChat() } else { select(browsable.first { $0.id == current }) }
    }

    private func selectNewChat() {
        preview = []
        browsed = Self.newChat
    }

    private func save() {
        let place = place, chat = openChat
        kept.removeAll { $0.id == current }
        if keepCount > 0, let chat { kept.insert(chat, at: place) }
        trim()
    }

    /// Sending a message is what moves a chat, to the top. One that fails puts it back above those that were below it.
    private func moveOpenChat(above others: [KeptChat.ID]? = nil, sent: Date?) {
        guard let index = kept.firstIndex(where: { $0.id == current }) else { return }
        var chat = kept.remove(at: index)
        chat.lastSent = sent
        // Some of them can be gone by now.
        let place = others.map { others in kept.firstIndex { others.contains($0.id) } ?? kept.endIndex } ?? 0
        kept.insert(chat, at: place)
    }

    /// The open chat's week starts when it closes.
    private func markUsed() {
        guard let index = kept.firstIndex(where: { $0.id == current }) else { return }
        kept[index].lastUsed = .now
    }

    private func allowed(count: Int, hours: Int) -> ArraySlice<KeptChat> {
        // The open chat takes a place once it has a reply. A message that fails to send must not cost an earlier chat.
        let answered = messages.contains { !$0.fromUser }
        return recent.filter { $0.expires(after: hours) > .now }.prefix(max(count - (answered ? 1 : 0), 0))
    }

    /// How many recent chats these settings would delete.
    func losses(count: Int, hours: Int) -> Int { recent.count - allowed(count: count, hours: hours).count }

    /// Deletes chats that are over the limit or expired, then waits for the next one to expire.
    private func trim() {
        let allowed = Set(allowed(count: keepCount, hours: keepHours).map(\.id))
        kept.removeAll { $0.id != current && !allowed.contains($0.id) }
        KeptChat.save(kept)
        if browsing, !browsesNewChat || browsable.isEmpty, !browsable.contains(where: { $0.id == browsed }) {
            selectCurrent()
        }
        expiry?.cancel()
        guard let next = recent.map({ $0.expires(after: keepHours) }).min() else { return }
        expiry = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
                self?.trim()
            } catch {}
        }
    }

    func close() {
        if !outdated { session?.saveModels() }
        session?.close()
        session = nil
        outdated = false
        resumable = nil
    }

    func shutDown() async {
        // Includes as much of a running reply as has arrived.
        if messages.isEmpty { KeptChat.save(kept) } else { save() }
        sessionBeforeEdit?.close()
        sessionBeforeEdit = nil
        close()
        await T3Session.finishClosing()
    }

    private func change(to next: ModelChoice) -> String? {
        guard let lastUsed else { return nil }
        let modelChanged = lastUsed.model.id != next.model.id
        let effortChanged = lastUsed.effort != nil && next.effort != nil && lastUsed.effort?.id != next.effort?.id
        let speedChanged = lastUsed.fast != next.fast
        guard modelChanged || effortChanged || speedChanged else { return nil }
        func describe(_ choice: ModelChoice) -> String {
            let speed = choice.fast ? "Fast" : modelChanged || effortChanged ? nil : "Normal"
            return [modelChanged ? choice.model.shortName : nil, effortChanged ? choice.effort?.label : nil,
                    speedChanged ? speed : nil].compactMap { $0 }.joined(separator: " ")
        }
        return describe(lastUsed) + " → " + describe(next)
    }

    // MARK: Moving to another app

    /// Moves the chat shown beside the sidebar, to the usual app if none is given.
    func moveBrowsed(to app: Destination? = nil) {
        guard browsing, let app = app ?? destination, !browsesNewChat else { return }
        guard browsed != nil, browsed != current else { return move(to: app, with: promptEdit?.original ?? currentDraft) }
        guard !busy, let chat = recent.first(where: { $0.id == browsed }) else { return }
        move(Self.lines(in: Self.messages(in: chat)), to: app, titled: chat.title, saying: nil) { [weak self] in
            if app.confirms { self?.delete(chat.id) } else { self?.closeSidebar() }
        }
    }

    /// The chat as text. Pasted pictures aren't files, so only the session that has them can say where they are.
    private static func lines(in messages: some Sequence<Message>, at place: (SharedFile) -> String? = \.path) -> [Destination.Line] {
        messages.map { .init(text: $0.text + SharedFile.note($0.files, at: place), fromUser: $0.fromUser) }
    }

    /// Hands the last request to an app that can do it. T3 Code is sent it again, and the others open the chat.
    func continueInApp() {
        guard !busy, promptEdit == nil, let app = destination else { return }
        guard app == .t3, let index = messages.lastIndex(where: \.fromUser) else { return move(to: app, with: currentDraft) }
        let request = Self.lines(in: [messages[index]])[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let unsent = currentDraft
        move(Self.lines(in: messages[..<index]), to: app, titled: KeptChat.title(for: messages[0].text, files: messages[0].files),
             saying: request) { [weak self] in
            guard let self else { return }
            kept.removeAll { $0.id == self.current }
            reset()
            restoreDraft(unsent)
        }
    }

    // MARK: Sharing files

    /// Adds files, folders or a picture to the message. Returns false if there is nothing to add.
    @discardableResult func attach(from pasteboard: NSPasteboard) -> Bool {
        guard moving == nil, !browsing else { return false }
        let files = Self.files(on: pasteboard)
        let picture = files.isEmpty ? Self.picture(on: pasteboard) : nil
        guard !files.isEmpty || picture != nil else { return false }
        closePicker()
        if let picture { attached.append(SharedFile(picture: picture)) }
        var refused: [String] = []
        for file in files {
            guard let path = FileAccess.canonical(file.path), !FileAccess.isSecret(path) else {
                refused.append(file.lastPathComponent)
                continue
            }
            if !attached.contains(where: { $0.path == path }) { attached.append(SharedFile(path: path)) }
        }
        if !refused.isEmpty {
            error = "scrap chat doesn’t open \(refused.formatted(.list(type: .or))), because it can hold passwords, keys or private app data."
        }
        focusMessage?()
        return true
    }

    static func canAttach(from pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pasteboard.string(forType: .string) == nil && pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    private static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private static func picture(on pasteboard: NSPasteboard) -> Data? {
        // Copied text, such as from a spreadsheet, can come with a picture of itself.
        guard pasteboard.string(forType: .string) == nil else { return nil }
        return pasteboard.data(forType: .png)
            ?? pasteboard.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }

    func removeFile(_ file: SharedFile) {
        attached.removeAll { $0.id == file.id || file.path != nil && $0.path == file.path }
        if let path = file.path, mentioned.contains(where: { $0.path == path }) {
            unshared.insert(path)
            findMentions()
        }
    }

    private func findMentions() {
        let paths = draft.contains("/") || draft.contains("~") ? FileAccess.mentions(in: draft) : []
        unshared.formIntersection(paths)
        let wanted = paths.filter { !unshared.contains($0) }
        guard wanted != mentioned.map(\.path) else { return }
        // Those that stay keep their identity, so they don't flicker.
        mentioned = wanted.map { path in mentioned.first { $0.path == path } ?? SharedFile(path: path) }
    }

    /// Everything shared in this chat so far, which the model can read until the chat closes.
    private var sharedFiles: [SharedFile] { messages.flatMap(\.files) }

    private func move(to app: Destination, with draft: Draft) {
        move(to: app, saying: draft.prompt, keeping: app == .t3 ? nil : draft)
    }

    private func move(to app: Destination, saying next: String, keeping unsent: Draft? = nil) {
        guard !busy else { return }
        let next = app == .t3 ? next.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard !messages.isEmpty || !next.isEmpty else {
            error = "There’s no chat to \(app.confirms ? "move to" : "continue in") \(app.name) yet."
            return
        }
        move(Self.lines(in: messages), to: app, titled: KeptChat.title(for: messages.first?.text ?? next, files: messages.first?.files ?? []),
             saying: next.isEmpty ? nil : next) { [weak self] in
            guard let self else { return }
            // It lives in the other app now, so it shouldn't also turn up in recent chats.
            if app.confirms { kept.removeAll { $0.id == self.current } }
            reset()
            if let unsent { restoreDraft(unsent) }
        }
    }

    private func move(_ earlier: [Destination.Line], to app: Destination, titled title: String, saying next: String?,
                      then finish: @escaping () -> Void) {
        let choice = choice
        error = nil
        busy = true
        moving = app
        Task {
            let result: Result<() -> Void, Error>
            do {
                result = .success(try await app.take(earlier, title: title, saying: next, choice: choice))
            } catch {
                result = .failure(error)
            }
            busy = false
            moving = nil
            switch result {
            case .success(let show):
                finish()
                onMoved?()
                show()
            case .failure(let failure):
                closeSidebar()
                error = "Couldn’t \(app.confirms ? "move this chat to" : "continue this chat in") \(app.name). " + failure.localizedDescription
                resetIfExpired()
            }
        }
    }

    /// Starts a backend while the panel is open, so the first reply doesn't wait for it.
    private func warmUp() {
        guard !busy, hiddenAt == nil, session == nil else { return }
        // If this fails, sending tries again and shows why.
        session = try? T3Session()
        session?.warmUp(choice)
    }

    /// Ends the open chat's backend, keeping one that hasn't been used yet.
    private func replaceSession() {
        if hiddenAt != nil || session?.isFresh != true { close() }
        warmUp()
    }

    /// T3 delivers a reply in paragraphs. Each one runs out quickly instead of appearing at once.
    private func show(_ text: String, in id: Message.ID) {
        arrived[id] = text
        guard writing == nil else { return }
        writing = Task {
            while true {
                let behind = messages.indices.filter { index in
                    arrived[messages[index].id].map { $0 != messages[index].text } ?? false
                }
                guard !behind.isEmpty else { break }
                for index in behind {
                    let arrived = arrived[messages[index].id] ?? ""
                    let shown = messages[index].text
                    // T3 can also replace what it sent, which has nothing to run on from.
                    let next = arrived.hasPrefix(shown)
                        ? String(arrived.prefix(shown.count + max(12, (arrived.count - shown.count) / 4))) : arrived
                    messages[index].text = next
                    messages[index].content = RichText(next, growing: messages[index].content)
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
            arrived = arrived.filter { id, _ in messages.contains { $0.id == id } }
            writing = nil
        }
    }

    /// Shows what the model is doing. Reading a file takes no time, so each step stays up long enough to be read.
    private func show(activity next: String?) {
        activityEnd?.cancel()
        if let next { return activity = next }
        activityEnd = Task {
            do {
                try await Task.sleep(for: .seconds(1.2))
                activity = nil
            } catch {}
        }
    }

    /// Keeps the selection with the draft until it is sent or removed.
    func quote(_ text: String) {
        guard moving == nil, !browsing, !text.isEmpty else { return }
        draftQuotes.append(Quote(text: text))
    }

    func removeQuote(_ quote: Quote) {
        draftQuotes.removeAll { $0.id == quote.id }
    }

    func editPrompt(_ id: Message.ID) {
        guard canEditPrompt, id != editingPrompt, let message = messages.first(where: { $0.id == id && $0.fromUser }) else { return }
        let original = promptEdit?.original ?? currentDraft
        let excluded = Set(FileAccess.mentions(in: message.text)).subtracting(message.files.compactMap(\.path))
        promptEdit = PromptEdit(id: id, original: original)
        restoreDraft(Draft(text: message.text, attached: message.files, unshared: excluded))
        onModelButton = false
        focusMessage?()
    }

    func cancelPromptEdit() {
        endPromptEdit()
        focusMessage?()
    }

    private func endPromptEdit() {
        guard let promptEdit else { return }
        self.promptEdit = nil
        restoreDraft(promptEdit.original)
    }

    private func restoreDraft(_ saved: Draft) {
        unshared = saved.unshared
        attached = saved.attached
        draftQuotes = saved.quotes
        if draft == saved.text { findMentions() } else { draft = saved.text }
    }

    /// Ends the current reply and keeps what has arrived of it.
    func stop() {
        guard busy, moving == nil, !stopping, let session else { return }
        stopping = true
        stoppedAt = .now
        session.stop()
        givingUp = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(10))
                // Ending the backend ends the reply too. The next message starts a new one.
                if let self, self.session === session { close() }
            } catch {}
        }
    }

    /// Sends the message. While a reply is being written, it steers that reply or waits its turn, as
    /// T3 Code does; `other` does whichever of the two Return doesn't. With nothing typed after a
    /// reply was stopped, it resumes that reply.
    func send(other: Bool = false) {
        let saved = currentDraft
        let prompt = saved.prompt
        let files = draftFiles
        if let editingPrompt {
            guard canEditPrompt, !prompt.isEmpty || !files.isEmpty,
                  let index = messages.firstIndex(where: { $0.id == editingPrompt }) else { return }
            return start(prompt, files, replacing: index)
        }
        if busy {
            guard !prompt.isEmpty || !files.isEmpty, moving == nil else { return }
            let message = Queued(draft: saved, files: files)
            clearDraft()
            return (followUp == .steer) != other ? steer(message) : queued.append(message)
        }
        if prompt.isEmpty, files.isEmpty, canResume, let resumable { return start("Continue where you left off.", resuming: resumable) }
        guard !prompt.isEmpty || !files.isEmpty else { return }
        if attached.isEmpty, let request = Destination.request(in: prompt) {
            findApps()
            if let app = request.app ?? destination, apps.contains(app) {
                // The request itself isn't part of the chat.
                if app != .t3, !messages.isEmpty { draft = "" }
                return move(to: app, saying: request.next)
            }
        }
        clearDraft()
        start(prompt, files, restoring: saved)
    }

    /// Sends a waiting message now: into the reply being written, or on its own once that has ended.
    func sendNow(_ id: Queued.ID) {
        guard let index = queued.firstIndex(where: { $0.id == id }), moving == nil, promptEdit == nil else { return }
        let message = queued.remove(at: index)
        busy ? steer(message) : start(message.text, message.files, restoring: message.draft)
    }

    func removeQueued(_ id: Queued.ID) {
        queued.removeAll { $0.id == id }
    }

    /// Adds the message to the reply being written. When that can't be done, it waits its turn instead.
    private func steer(_ followUp: Queued) {
        guard let session, session.canSteer, !stopping else { return queued.append(followUp) }
        let text = followUp.text, files = followUp.files
        let message = Message(text: text, fromUser: true, content: RichText(text, typed: true), steered: true, files: files)
        messages.append(message)
        steers.append(message.id)
        save()
        let steered = current
        Task {
            do {
                try session.share(sharedFiles)
                try await session.steer(text + SharedFile.note(files, at: session.location), to: lastUsed ?? choice)
                // The reply can end first, and another chat be opened.
                if current == steered { moveOpenChat(sent: .now) }
            } catch {
                messages.removeAll { $0.id == message.id }
                steers.removeAll { $0 == message.id }
                queued.insert(followUp, at: 0)
            }
        }
    }

    /// The prompt, then each message steered into the reply being written.
    private var steers: [Message.ID] = []

    /// Starts a reply. Resuming one continues the stopped reply instead of showing the prompt.
    private func start(_ prompt: String, _ files: [SharedFile] = [], resuming stopped: String? = nil,
                       replacing index: Int? = nil, restoring unsent: Draft? = nil) {
        let choice = choice
        let previous = lastUsed
        let before = messages.count
        let started = Date()
        let edit = promptEdit
        let revision = edit.map { _ in currentDraft }
        let replaced = index.map { Array(messages[$0...]) }
        let previousRun = resumable
        let previousHandoff = needsFullApp
        if index != nil {
            // A fresh thread receives only the transcript before the edited prompt.
            if session?.isFresh == false {
                sessionBeforeEdit = session
                session = nil
            }
            lastUsed = nil
            endPromptEdit()
        }
        error = nil
        needsFullApp = false
        resumable = nil
        let asked = Message(text: prompt, fromUser: true, change: change(to: choice), content: RichText(prompt, typed: true), files: files)
        if let index { messages.replaceSubrange(index..., with: [asked]) }
        else if stopped == nil { messages.append(asked) }
        steers = [asked.id]
        lastUsed = choice
        let below = kept.dropFirst(place + 1).map(\.id), lastSent = kept.first { $0.id == current }?.lastSent
        moveOpenChat(sent: .now)
        if edit == nil { save() }
        busy = true
        Task {
            var stoppedNow = false
            defer {
                busy = false
                stopping = false
                activityEnd?.cancel()
                activity = nil
                givingUp?.cancel()
                save()
                renewSession()
                // Stopping can end the backend too.
                warmUp()
                resetIfExpired()
                // The next waiting message follows a reply that finished by itself.
                if !stoppedNow, error == nil, !queued.isEmpty {
                    let next = queued.removeFirst()
                    start(next.text, next.files, restoring: next.draft)
                }
            }
            do {
                let active = try session ?? T3Session()
                session = active
                let earlier = active.hasMessages || stopped != nil ? [] : Self.lines(in: messages.dropLast(), at: active.location)
                try active.share(sharedFiles)
                let message = prompt + SharedFile.note(files, at: active.location)
                // One reply for the text before the first steered message, then one after each.
                var replies: [Message.ID?] = []
                @MainActor func update(_ parts: [String]) {
                    for (index, text) in parts.enumerated() where !text.isEmpty || replies.count > index && replies[index] != nil {
                        while replies.count <= index { replies.append(nil) }
                        if replies[index] == nil {
                            let message = Message(text: "", fromUser: false)
                            replies[index] = message.id
                            // Right after the message it answers, which is the prompt or a steered one.
                            let after = index < steers.count ? messages.firstIndex { $0.id == steers[index] } : nil
                            let place = after.map { at in
                                messages[(at + 1)...].firstIndex { $0.fromUser && $0.steered } ?? messages.endIndex
                            } ?? messages.endIndex
                            messages.insert(message, at: stopped == nil || index > 0 ? place : messages.endIndex)
                        }
                        if let reply = replies[index] { show(text, in: reply) }
                    }
                }
                let result = try await active.send(KeptChat.prompt(message, after: earlier), to: choice, continuing: stopped,
                                                   onActivity: { self.show(activity: $0) }) { parts in
                    // The text stays as it was when the user stopped it.
                    if !self.stopping { update(parts) }
                }
                if edit != nil, !stopping, result.status != "completed", result.status != "waiting" {
                    throw T3CLI.Failure(result.error ?? "The T3 run ended with status \(result.status).")
                }
                sessionBeforeEdit?.close()
                sessionBeforeEdit = nil
                // It finished before it could be stopped.
                if stopping, result.status == "completed" { update(result.parts) }
                let seconds = Int(Date().timeIntervalSince(started).rounded())
                await writing?.value
                stoppedNow = stopping && result.status != "completed"
                if result.needsFullApp, !stoppedNow {
                    findApps()
                    needsFullApp = true
                }
                if let index = messages.lastIndex(where: { replies.contains($0.id) }) {
                    messages[index].seconds = seconds
                    messages[index].stopped = stoppedNow
                }
                if stoppedNow {
                    resumable = result.run
                    if replies.allSatisfy({ $0 == nil }) { error = "Stopped before the reply began." }
                } else if result.status == "waiting" {
                    error = "T3 is waiting for your answer. Send a follow-up below."
                } else if result.status != "completed" {
                    error = result.error ?? "The T3 run ended with status \(result.status)."
                }
            } catch {
                if !stopping { self.error = error.localizedDescription }
                if let index, let edit, let revision, let replaced {
                    session?.close()
                    session = sessionBeforeEdit
                    sessionBeforeEdit = nil
                    resumable = session == nil ? nil : previousRun
                    needsFullApp = previousHandoff
                    messages.replaceSubrange(index..., with: replaced)
                    promptEdit = PromptEdit(id: edit.id, original: currentDraft)
                    restoreDraft(revision)
                } else {
                    if stopped == nil {
                        let text = unsent?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? prompt
                        draft = text + (draft.isEmpty || text.isEmpty ? "" : "\n\n") + draft
                        if let unsent { draftQuotes.insert(contentsOf: unsent.quotes, at: 0) }
                        // Those the message names come back with its text.
                        attached = files.filter { file in !mentioned.contains { $0.path == file.path } } + attached
                    }
                    // Nothing was sent, so the next try can start over with a new backend.
                    if !stopping, session?.hasMessages != true { close() }
                    messages.removeAll { $0.id == asked.id }
                }
                lastUsed = previous
                // Part of a reply, or a steered message, means something was sent.
                if messages.count == before { moveOpenChat(above: below, sent: lastSent) }
                stoppedNow = true
            }
        }
    }
}
