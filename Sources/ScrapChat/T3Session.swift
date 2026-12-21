import Foundation

@MainActor
final class T3Session {
    struct Reply {
        let status: String
        let reply: String?
        let error: String?
        /// The run that wrote it, which a stopped reply can be resumed from.
        let run: String?
        /// The text before the first steered message, then the text after each one.
        let parts: [String]
        /// The model asked for another app, or tried something that scrap chat doesn't allow.
        let needsFullApp: Bool
    }

    private let folder: ChatFolder
    private var workspace: URL { folder.workspace }
    private var base: URL { folder.t3 }
    private var tools: ChatTools { ChatTools(folder: folder.url, workspace: workspace) }
    private var cli: T3CLI { T3CLI(folder: workspace, temporary: folder.url) }
    private lazy var server = T3Server(home: base, cli: cli)
    private var starting: Task<Void, Error>?
    private var warming = false
    private var closed = false
    private var connection: T3Connection?
    private let thread = T3Server.id()
    private var selection: NSDictionary = [:]
    private var turn: Turn?
    /// The run that is waiting for the user to answer a question.
    private var question: String?
    /// The user stopped the reply, maybe before T3 had started it.
    private var stopRequested = false
    private(set) var hasMessages = false
    private var failed = false
    /// Nothing was said here yet, so a new chat can use it.
    var isFresh: Bool { !hasMessages && !failed && (warming || server.isRunning) }

    init() throws {
        try T3CLI.checkInstalled()
        folder = try ChatFolder.create(accounts: ModelCatalog.accounts())
        do {
            try tools.prepare()
        } catch {
            delete()
            throw error
        }
    }

    /// Where the model finds something that was shared with it. Nil if it's gone.
    func location(of file: SharedFile) -> String? { tools.location(of: file) }

    /// Sets what the model can read, before the message that needs it is sent.
    func share(_ files: [SharedFile]) throws { try tools.share(files) }

    /// Keeps the models this backend found, so new ones show up in the picker.
    func saveModels() { ModelCatalog.update(fromChat: base) }

    /// Closed chats that are still being deleted.
    private static var closing: [ChatFolder] = []
    private var stopping: Bool { warming || server.isRunning }

    func close() {
        closed = true
        connection?.close()
        Self.closing.removeAll(where: \.isSettled)
        Self.closing.append(folder)
        folder.markClosed()
        if stopping { server.stop() } else { delete() }
    }

    private func delete() {
        Task.detached { [folder] in folder.delete() }
    }

    /// Waits briefly for closed chats, so quitting right after one ends leaves nothing behind.
    static func finishClosing() async {
        for _ in 0..<80 where closing.contains(where: { !$0.isSettled }) { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Deletes what earlier chats left, after a crash or a problem.
    static func removeLeftovers() {
        Task.detached(priority: .utility) {
            for folder in ChatFolder.leftovers() { folder.delete() }
        }
    }

    /// Starts the backend unless it already has been.
    func warmUp(_ choice: ModelChoice) {
        guard starting == nil else { return }
        selection = Self.selection(choice)
        warming = true
        starting = Task {
            defer {
                warming = false
                // A command that was still running could have written here after the backend stopped.
                if closed, !server.isRunning { delete() }
            }
            do {
                try await start()
            } catch {
                failed = true
                throw error
            }
        }
    }

    /// Sends a message and follows the reply, passing on its text so far each time more arrives, and what the
    /// model is doing, such as "Searching the web", or nil once that is done. Each message steered into it starts a new part of the text.
    func send(_ prompt: String, to choice: ModelChoice, continuing stopped: String? = nil,
              onActivity: @escaping (String?) -> Void = { _ in }, onText: @escaping ([String]) -> Void) async throws -> Reply {
        stopRequested = false
        warmUp(choice)
        try await starting?.value
        guard server.isRunning else {
            throw T3CLI.Failure("The T3 backend stopped. Start a new chat to reconnect.")
        }
        if connection?.isOpen != true { try await connect() }
        guard let connection else { throw CancellationError() }

        let wanted = Self.selection(choice)
        if selection != wanted {
            try await connection.call("dispatchCommand", [
                "type": "thread.model-selection.set", "commandId": T3Server.id(), "threadId": thread,
                "modelSelection": wanted,
            ])
            selection = wanted
        }

        // Stopped while the backend was starting, so nothing has been sent yet.
        guard !stopRequested else { throw CancellationError() }
        let message = T3Server.id()
        turn = Turn(message: message, run: question, onText: onText, onActivity: onActivity)
        do {
            if question != nil {
                // T3's CLI matches an answer to the question's options.
                _ = try await cli.run(["thread", "send", "--base-dir", base.path, "--json", thread, "-"], input: prompt)
                question = nil
            } else {
                try await connection.call("dispatchCommand", [
                    "type": "message.dispatch", "commandId": T3Server.id(), "threadId": thread, "messageId": message,
                    "createdBy": "user", "creationSource": "web", "text": prompt, "attachments": [],
                    "modelSelection": wanted, "dispatchMode": ["type": "start_immediately"],
                ].merging(stopped.map { ["manualContinuationOfRunId": $0] } ?? [:]) { $1 })
            }
        } catch {
            turn = nil
            throw error
        }
        hasMessages = true
        let reply = await withCheckedContinuation { continuation in
            if let result = turn?.result {
                turn = nil
                continuation.resume(returning: result)
            } else {
                turn?.finished = continuation
            }
        }
        if reply.status == "completed" { folder.markUsed(choice.model.driver) }
        return reply
    }

    /// Ends the current reply, or the next one if T3 hasn't started it yet.
    func stop() {
        stopRequested = true
        interrupt()
    }

    private func interrupt() {
        guard stopRequested, let turn, let connection else { return }
        for run in [turn.run].compactMap({ $0 }) + turn.pending {
            Task {
                try? await connection.call("dispatchCommand", [
                    "type": "run.interrupt", "commandId": T3Server.id(), "threadId": thread, "runId": run,
                ])
            }
        }
    }

    /// Whether a message can join the reply that is being written.
    var canSteer: Bool { turn?.run != nil && turn?.result == nil && !stopRequested && connection?.isOpen == true }

    /// Adds a message to the reply that is being written, the way T3 Code steers. A model that can't take
    /// it mid-reply answers it right after, and the reply goes on until that answer is done too.
    func steer(_ text: String, to choice: ModelChoice) async throws {
        guard canSteer, let connection else { throw CancellationError() }
        let message = T3Server.id()
        turn?.steers.append(message)
        turn?.unresolved.insert(message)
        do {
            try await connection.call("dispatchCommand", [
                "type": "message.dispatch", "commandId": T3Server.id(), "threadId": thread, "messageId": message,
                "createdBy": "user", "creationSource": "web", "text": text, "attachments": [],
                "modelSelection": Self.selection(choice), "deliveryIntent": "steer",
                "dispatchMode": ["type": "start_immediately"],
            ])
        } catch {
            turn?.steers.removeAll { $0 == message }
            resolve(message, in: nil)
            throw error
        }
    }

    // MARK: Following a reply

    private struct Turn {
        let message: String
        var run: String?
        var texts: [(id: String, text: String)] = []
        /// Messages steered into the reply, in the order they were sent.
        var steers: [String] = []
        /// Steered messages T3 hasn't placed yet.
        var unresolved: Set<String> = []
        /// Runs T3 started for steered messages, to follow once the current one is done.
        var pending: [String] = []
        /// Messages still being written that T3 hasn't sent whole.
        var partial: Set<String> = []
        /// Where each steered message falls among the texts.
        var breaks: [Int] = []
        /// How the run ended, while a steered message could still start another.
        var ended: String?
        /// Tells a wait for T3 apart from later ones.
        var wait = UUID()
        var error: String?
        var needsFullApp = false
        var result: Reply?
        var finished: CheckedContinuation<Reply, Never>?
        let onText: ([String]) -> Void
        let onActivity: (String?) -> Void
        /// The tools in use, by T3's ID for each use.
        var activities: [(id: String, label: String)] = []

        init(message: String, run: String?, onText: @escaping ([String]) -> Void, onActivity: @escaping (String?) -> Void) {
            self.onActivity = onActivity
            self.message = message
            self.run = run
            self.onText = onText
        }

        private static func join(_ texts: ArraySlice<(id: String, text: String)>) -> String {
            texts.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        var text: String { Self.join(texts[...]) }
        /// The text before the first steered message, then the text after each one.
        var parts: [String] {
            zip([0] + breaks, breaks + [texts.count]).map { Self.join(texts[$0..<max($0, $1)]) }
        }
    }

    private func follow(_ event: String, _ payload: [String: Any]) {
        guard turn != nil else { return }
        switch event {
        case "run.created", "run.updated":
            guard let run = payload["id"] as? String, let status = payload["status"] as? String else { return }
            let message = payload["userMessageId"] as? String
            if message == turn?.message, turn?.run != run {
                turn?.run = run
                interrupt()
            }
            if let message, turn?.steers.contains(message) == true { follow(run, after: message) }
            guard run == turn?.run else { return }
            if ["completed", "failed", "cancelled", "interrupted", "rolled_back"].contains(status) { end(status) }
        case "message.updated":
            guard let id = payload["id"] as? String else { return }
            if payload["role"] as? String == "user", turn?.unresolved.contains(id) == true {
                return resolve(id, in: payload["runId"] as? String)
            }
            guard payload["role"] as? String == "assistant", let run = turn?.run, payload["runId"] as? String == run,
                  let text = payload["text"] as? String else { return }
            turn?.partial.remove(id)
            write(text, in: id)
        case "turn-item.updated":
            guard let run = turn?.run, payload["runId"] as? String == run else { return }
            switch payload["type"] as? String {
            case "error": turn?.error = (payload["failure"] as? [String: Any])?["message"] as? String
            case "web_search":
                noteActivity(payload)
            case "dynamic_tool":
                noteActivity(payload)
                if (payload["toolName"] as? String)?.hasSuffix(FileTools.handoff) == true { turn?.needsFullApp = true }
            case "command_execution", "file_change":
                // These tools are turned off, so an update to T3, Claude Code or Codex must have brought one back.
                guard payload["status"] as? String == "completed" else { return }
                turn?.error = "The model used a tool that scrap chat turns off, so the reply was stopped. scrap chat needs an update."
                stop()
                finish("failed")
            case "assistant_message":
                // Codex's messages are only updated once they are whole. Until then, their text comes this way.
                guard let id = payload["messageId"] as? String, let text = payload["text"] as? String else { return }
                if payload["status"] as? String == "cancelled" {
                    // Codex took back what it had written so far.
                    if turn?.partial.remove(id) != nil { write("", in: id) }
                } else if payload["streaming"] as? Bool == true {
                    if turn?.texts.contains(where: { $0.id == id }) == false { turn?.partial.insert(id) }
                    write(text, in: id)
                }
            default: break
            }
        case "runtime-request.updated":
            guard payload["status"] as? String == "pending" else { return }
            if let request = payload["id"] as? String, let kind = payload["kind"] as? String, Self.approvals.contains(kind) {
                return decline(request)
            }
            question = turn?.run
            finish("waiting")
        default: break
        }
    }

    private func noteActivity(_ item: [String: Any]) {
        guard let id = item["id"] as? String, let label = activity(item) else { return }
        // Codex only says what it searched for once it is done.
        turn?.onActivity(label)
        turn?.activities.removeAll { $0.id == id }
        if ["pending", "running"].contains(item["status"] as? String) { return turn?.activities.append((id, label)) ?? () }
        turn?.onActivity(turn?.activities.last?.label)
    }

    /// What the model is doing with a tool.
    private func activity(_ item: [String: Any]) -> String? {
        func short(_ text: String) -> String { text.count > 42 ? text.prefix(41) + "…" : text }
        if item["type"] as? String == "web_search" {
            guard let words = (item["patterns"] as? [String])?.first(where: { !$0.isEmpty }) else { return "Searching the web" }
            if words.hasPrefix("http"), let host = URL(string: words)?.host() {
                return "Reading " + short(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
            }
            return "Searching for “\(short(words))”"
        }
        // Claude Code and Codex each put the server's name before the tool's in their own way.
        guard let tool = item["toolName"] as? String, tool.contains(FileTools.server) else { return nil }
        let path = (item["input"] as? [String: Any])?["path"] as? String
        // Pasted pictures are kept with the chat, under names that mean nothing to the user.
        if path?.contains(folder.name) == true { return "Looking at the picture" }
        let name = path.map { short(($0 as NSString).lastPathComponent) }
        if tool.hasSuffix("read_file") { return "Reading " + (name ?? "a file") }
        if tool.hasSuffix("list_folder") { return "Looking in " + (name ?? "a folder") }
        return nil
    }

    /// What T3 asks the user to allow. Nothing in a chat needs it, so the answer is always no.
    private static let approvals: Set = ["command", "file-read", "file-change", "mcp-elicitation", "permission"]

    private func decline(_ request: String) {
        turn?.needsFullApp = true
        Task {
            try? await connection?.call("dispatchCommand", [
                "type": "runtime-request.respond", "commandId": T3Server.id(), "threadId": thread, "requestId": request,
                "decision": "decline",
            ])
        }
    }

    private func write(_ text: String, in message: String) {
        if let index = turn?.texts.firstIndex(where: { $0.id == message }) {
            guard turn?.texts[index].text != text else { return }
            turn?.texts[index].text = text
        } else {
            turn?.texts.append((message, text))
        }
        if let turn { turn.onText(turn.parts) }
    }

    /// A steered message that T3 gave a run of its own, because the model couldn't take it mid-reply.
    private func follow(_ run: String, after message: String) {
        guard run != turn?.run, turn?.pending.contains(run) == false else { return }
        turn?.pending.append(run)
        interrupt()
        if let ended = turn?.ended { end(ended) }
    }

    /// T3 has placed a steered message, in the current reply or in a run of its own.
    private func resolve(_ message: String, in run: String?) {
        guard turn?.unresolved.remove(message) != nil else { return }
        if let run {
            let place = turn?.texts.count ?? 0
            turn?.breaks.append(place)
            follow(run, after: message)
        }
        if let ended = turn?.ended, turn?.unresolved.isEmpty == true {
            turn?.ended = nil
            end(ended)
        }
    }

    /// A finished run hands over to the next steered message's run, if there is one.
    private func end(_ status: String) {
        guard status == "completed", let turn else { return finish(status) }
        if let next = turn.pending.first {
            self.turn?.pending.removeFirst()
            self.turn?.run = next
            self.turn?.ended = nil
            return
        }
        // A message steered in as the reply ended has no answer yet: T3 moves it to a run of its own.
        let unanswered = turn.breaks.last == turn.texts.count
        guard !turn.unresolved.isEmpty || unanswered else { return finish(status) }
        guard turn.ended == nil else { return }
        let wait = UUID()
        self.turn?.ended = status
        self.turn?.wait = wait
        // Don't wait long for T3 to place a message.
        Task {
            try? await Task.sleep(for: .seconds(4))
            guard self.turn?.wait == wait, self.turn?.ended == status else { return }
            self.turn?.unresolved.removeAll()
            finish(status)
        }
    }

    private func finish(_ status: String, error: String? = nil) {
        guard let turn, turn.result == nil else { return }
        let result = Reply(status: status, reply: turn.text, error: error ?? turn.error, run: turn.run, parts: turn.parts,
                           needsFullApp: turn.needsFullApp)
        if let finished = turn.finished {
            self.turn = nil
            finished.resume(returning: result)
        } else {
            self.turn?.result = result
        }
    }

    // MARK: Starting

    private static func selection(_ choice: ModelChoice) -> NSDictionary {
        ["instanceId": choice.model.provider, "model": choice.model.slug,
         "options": choice.options.map { ["id": $0.id, "value": $0.value] }]
    }

    private func start() async throws {
        try await ModelCatalog.copySettings(to: base, tools: tools)
        guard !closed else { throw CancellationError() }
        try await server.start { [folder] in
            // After an unexpected exit, the chat is deleted once it is closed.
            if folder.isClosed { folder.delete() }
        }
        let project = T3Server.id()
        try await server.post("api/projects/mutate", [
            "type": "project.create", "commandId": T3Server.id(), "projectId": project, "title": "scrap chat",
            "workspaceRoot": workspace.path,
        ])
        try await connect(creatingIn: project)
    }

    private func connect(creatingIn project: String? = nil) async throws {
        let connection = try await server.connect()
        guard !closed else {
            connection.close()
            throw CancellationError()
        }
        connection.onEvent = { [weak self] in self?.follow($0, $1) }
        connection.onClose = { [weak self] in self?.finish("failed", error: "scrap chat lost its connection to T3.") }
        self.connection = connection
        if let project {
            try await connection.call("launchThread", [
                "commandId": T3Server.id(), "threadId": thread, "projectId": project, "title": "scrap chat",
                "modelSelection": selection, "runtimeMode": "approval-required", "interactionMode": "default",
                "workspaceStrategy": ["type": "root"],
            ])
        }
        try await connection.call("subscribeThread", ["threadId": thread])
    }
}
