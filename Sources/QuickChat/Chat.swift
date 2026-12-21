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
    }

    /// What Return does while a reply is being written, as in T3 Code. ⌘⇧Return does the other.
    enum FollowUp: String { case steer, queue }

    struct Queued: Identifiable {
        let id = UUID()
        let text: String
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
    @Published var draft = ""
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
    var canResume: Bool { !busy && resumable != nil && moving == nil }
    /// The user stopped the reply and T3 is ending it.
    @Published private(set) var stopping = false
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
    /// How many earlier chats can be reopened, not counting the open one.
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
    /// Newest first. Includes the open chat, so it survives a crash or quitting.
    @Published private var kept: [KeptChat] = []
    private(set) var current = UUID()
    private var expiry: Task<Void, Never>?

    /// Whether the sidebar of recent chats is open.
    @Published private(set) var browsing = false {
        didSet { if browsing != oldValue { pinnedWidth = measuredWidth?() } }
    }
    /// The chat shown while browsing. Return opens it.
    @Published private(set) var browsed: KeptChat.ID?
    private(set) var preview: [Message] = []
    /// Holds the chat's width still while the panel grows or shrinks around the sidebar.
    @Published var pinnedWidth: CGFloat?
    var measuredWidth: (() -> CGFloat)?
    var recent: [KeptChat] { kept.filter { $0.id != current } }
    /// The open chat, then the recent ones.
    var browsable: [KeptChat] { (openChat.map { [$0] } ?? []) + recent }
    /// Stands for the New Chat row above them, so there is always another row to move to.
    static let newChat = UUID()
    var browsesNewChat: Bool { browsing && browsed == Self.newChat }
    var browsesOpenChat: Bool { browsing && browsed == current }
    private var openChat: KeptChat? {
        guard !messages.isEmpty else { return nil }
        let lines = messages.map {
            KeptChat.Line(text: $0.text, fromUser: $0.fromUser, change: $0.change, seconds: $0.seconds,
                          stopped: $0.stopped ? true : nil)
        }
        return KeptChat(id: current, model: lastUsed?.model.id, effort: lastUsed?.effort?.id, lines: lines,
                        lastUsed: .now, fast: lastUsed?.fast)
    }

    private var session: T3Session?
    /// The providers changed after the session started.
    private var outdated = false
    /// The apps chats can move to. Checked each time the sidebar or menu opens.
    @Published private(set) var apps: [Destination] = []
    var destination: Destination? { apps.contains(usualApp) ? usualApp : apps.first }
    var manageModels: (() -> Void)?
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
        draft = ""
    }

    private func startOver() {
        replaceSession()
        queued = []
        current = UUID()
        messages = []
        lastUsed = nil
        error = nil
    }

    /// Reopens an earlier chat. The one it replaces is already saved.
    func reopen(_ chat: KeptChat) {
        guard !busy else { return }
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
        save()
    }

    private static func messages(in chat: KeptChat) -> [Message] {
        chat.lines.map {
            Message(text: $0.text, fromUser: $0.fromUser, change: $0.change, seconds: $0.seconds,
                    stopped: $0.stopped == true, content: RichText($0.text, typed: $0.fromUser))
        }
    }

    func deleteRecent() {
        kept.removeAll { $0.id != current }
        trim()
    }

    // MARK: Sidebar

    func openSidebar() {
        closePicker()
        select(browsable.first)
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
            preview = []
            browsed = Self.newChat
        }
    }

    /// Opens the selected chat. With no other chat to open, this only closes the sidebar.
    func openBrowsed() {
        if browsesNewChat, !messages.isEmpty, !busy { return reset() }
        if !busy, let chat = recent.first(where: { $0.id == browsed }) { reopen(chat) } else { closeSidebar() }
    }

    /// Deletes the selected chat for good and moves on to the one after it.
    func deleteBrowsed() {
        if let browsed { delete(browsed) }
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

    private func save() {
        kept.removeAll { $0.id == current }
        if keepCount > 0, let openChat { kept.insert(openChat, at: 0) }
        trim()
    }

    /// The open chat's week starts when it closes.
    private func markUsed() {
        guard let index = kept.firstIndex(where: { $0.id == current }) else { return }
        kept[index].lastUsed = .now
    }

    private func allowed(count: Int, hours: Int) -> ArraySlice<KeptChat> {
        recent.filter { $0.expires(after: hours) > .now }.prefix(count)
    }

    /// How many recent chats these settings would delete.
    func losses(count: Int, hours: Int) -> Int { recent.count - allowed(count: count, hours: hours).count }

    /// Deletes chats that are over the limit or expired, then waits for the next one to expire.
    private func trim() {
        let allowed = Set(allowed(count: keepCount, hours: keepHours).map(\.id))
        kept.removeAll { $0.id != current && !allowed.contains($0.id) }
        KeptChat.save(kept)
        if browsing, !browsesNewChat || browsable.isEmpty, !browsable.contains(where: { $0.id == browsed }) {
            select(browsable.first)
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
        guard browsed != nil, browsed != current else { return move(to: app, saying: draft) }
        guard !busy, let chat = recent.first(where: { $0.id == browsed }) else { return }
        move(chat.lines.map { .init(text: $0.text, fromUser: $0.fromUser) }, to: app, titled: chat.title, saying: nil) { [weak self] in
            if app.confirms { self?.delete(chat.id) } else { self?.closeSidebar() }
        }
    }

    private static func lines(in messages: some Sequence<Message>) -> [Destination.Line] {
        messages.map { .init(text: $0.text, fromUser: $0.fromUser) }
    }

    private func move(to app: Destination, saying next: String) {
        guard !busy else { return }
        // Only T3 Code can be sent a message. For the others it stays in the message box.
        let unsent = app == .t3 ? "" : next
        let next = app == .t3 ? next.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard !messages.isEmpty || !next.isEmpty else {
            error = "There’s no chat to \(app.confirms ? "move to" : "continue in") \(app.name) yet."
            return
        }
        move(Self.lines(in: messages), to: app, titled: KeptChat.title(for: messages.first?.text ?? next),
             saying: next.isEmpty ? nil : next) { [weak self] in
            guard let self else { return }
            // It lives in the other app now, so it shouldn't also turn up in recent chats.
            if app.confirms { kept.removeAll { $0.id == self.current } }
            reset()
            draft = unsent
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

    /// Adds the text to the message as a Markdown quote, with room to reply under it.
    func quote(_ text: String) {
        let quoted = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        let written = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = (written.isEmpty ? "" : written + "\n\n") + quoted + "\n\n"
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
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if busy {
            guard !prompt.isEmpty, moving == nil else { return }
            draft = ""
            return (followUp == .steer) != other ? steer(prompt) : queued.append(Queued(text: prompt))
        }
        if prompt.isEmpty, canResume, let resumable { return start("Continue where you left off.", resuming: resumable) }
        guard !prompt.isEmpty else { return }
        if let request = Destination.request(in: prompt) {
            findApps()
            if let app = request.app ?? destination, apps.contains(app) {
                // The request itself isn't part of the chat.
                if app != .t3, !messages.isEmpty { draft = "" }
                return move(to: app, saying: request.next)
            }
        }
        draft = ""
        start(prompt)
    }

    /// Sends a waiting message now: into the reply being written, or on its own once that has ended.
    func sendNow(_ id: Queued.ID) {
        guard let index = queued.firstIndex(where: { $0.id == id }), moving == nil else { return }
        let message = queued.remove(at: index)
        busy ? steer(message.text) : start(message.text)
    }

    func removeQueued(_ id: Queued.ID) {
        queued.removeAll { $0.id == id }
    }

    /// Adds the message to the reply being written. When that can't be done, it waits its turn instead.
    private func steer(_ text: String) {
        guard let session, session.canSteer, !stopping else { return queued.append(Queued(text: text)) }
        let message = Message(text: text, fromUser: true, content: RichText(text, typed: true), steered: true)
        messages.append(message)
        steers.append(message.id)
        save()
        Task {
            do {
                try await session.steer(text, to: lastUsed ?? choice)
            } catch {
                messages.removeAll { $0.id == message.id }
                steers.removeAll { $0 == message.id }
                queued.insert(Queued(text: text), at: 0)
            }
        }
    }

    /// The prompt, then each message steered into the reply being written.
    private var steers: [Message.ID] = []

    /// Starts a reply. Resuming one continues the stopped reply instead of showing the prompt.
    private func start(_ prompt: String, resuming stopped: String? = nil) {
        let choice = choice
        let previous = lastUsed
        let started = Date()
        error = nil
        resumable = nil
        let asked = Message(text: prompt, fromUser: true, change: change(to: choice), content: RichText(prompt, typed: true))
        if stopped == nil { messages.append(asked) }
        steers = [asked.id]
        lastUsed = choice
        save()
        busy = true
        Task {
            var stoppedNow = false
            defer {
                busy = false
                stopping = false
                givingUp?.cancel()
                save()
                renewSession()
                // Stopping can end the backend too.
                warmUp()
                resetIfExpired()
                // The next waiting message follows a reply that finished by itself.
                if !stoppedNow, error == nil, !queued.isEmpty { start(queued.removeFirst().text) }
            }
            do {
                let active = try session ?? T3Session()
                session = active
                let earlier = active.hasMessages || stopped != nil ? [] : Self.lines(in: messages.dropLast())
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
                let result = try await active.send(KeptChat.prompt(prompt, after: earlier), to: choice, continuing: stopped) { parts in
                    // The text stays as it was when the user stopped it.
                    if !self.stopping { update(parts) }
                }
                // It finished before it could be stopped.
                if stopping, result.status == "completed" { update(result.parts) }
                let seconds = Int(Date().timeIntervalSince(started).rounded())
                await writing?.value
                stoppedNow = stopping && result.status != "completed"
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
                if stopped == nil { draft = prompt + (draft.isEmpty ? "" : "\n\n" + draft) }
                // Nothing was sent, so the next try can start over with a new backend.
                if !stopping, session?.hasMessages != true { close() }
                messages.removeAll { $0.id == asked.id }
                lastUsed = previous
                stoppedNow = true
            }
        }
    }
}
