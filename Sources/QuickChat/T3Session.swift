import Foundation

@MainActor
final class T3Session {
    struct Reply {
        let status: String
        let reply: String?
        let error: String?
    }

    private let folder: ChatFolder
    private var workspace: URL { folder.workspace }
    private var base: URL { folder.t3 }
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
            try ModelCatalog.copySettings(to: base)
        } catch {
            delete()
            throw error
        }
    }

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

    /// Sends a message and follows the reply, passing on its text so far each time more arrives.
    func send(_ prompt: String, to choice: ModelChoice,
              onText: @escaping (String) -> Void) async throws -> Reply {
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
        turn = Turn(message: message, run: question, onText: onText)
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
                ])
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
        guard stopRequested, let run = turn?.run, let connection else { return }
        Task {
            try? await connection.call("dispatchCommand", [
                "type": "run.interrupt", "commandId": T3Server.id(), "threadId": thread, "runId": run,
            ])
        }
    }

    // MARK: Following a reply

    private struct Turn {
        let message: String
        var run: String?
        var texts: [(id: String, text: String)] = []
        var error: String?
        var result: Reply?
        var finished: CheckedContinuation<Reply, Never>?
        let onText: (String) -> Void

        init(message: String, run: String?, onText: @escaping (String) -> Void) {
            self.message = message
            self.run = run
            self.onText = onText
        }

        var text: String { texts.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n") }
    }

    private func follow(_ event: String, _ payload: [String: Any]) {
        guard turn != nil else { return }
        switch event {
        case "run.created", "run.updated":
            guard let run = payload["id"] as? String, let status = payload["status"] as? String else { return }
            if payload["userMessageId"] as? String == turn?.message, turn?.run != run {
                turn?.run = run
                interrupt()
            }
            guard run == turn?.run else { return }
            if ["completed", "failed", "cancelled", "interrupted", "rolled_back"].contains(status) { finish(status) }
        case "message.updated":
            guard payload["role"] as? String == "assistant", let run = turn?.run, payload["runId"] as? String == run,
                  let id = payload["id"] as? String, let text = payload["text"] as? String else { return }
            if let index = turn?.texts.firstIndex(where: { $0.id == id }) {
                turn?.texts[index].text = text
            } else {
                turn?.texts.append((id, text))
            }
            if let turn { turn.onText(turn.text) }
        case "turn-item.updated":
            guard payload["type"] as? String == "error", let run = turn?.run, payload["runId"] as? String == run else { return }
            turn?.error = (payload["failure"] as? [String: Any])?["message"] as? String
        case "runtime-request.updated":
            guard payload["status"] as? String == "pending" else { return }
            question = turn?.run
            finish("waiting")
        default: break
        }
    }

    private func finish(_ status: String, error: String? = nil) {
        guard let turn, turn.result == nil else { return }
        let result = Reply(status: status, reply: turn.text, error: error ?? turn.error)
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
        guard !closed else { throw CancellationError() }
        try await server.start { [folder] in
            // After an unexpected exit, the chat is deleted once it is closed.
            if folder.isClosed { folder.delete() }
        }
        let project = T3Server.id()
        try await server.post("api/projects/mutate", [
            "type": "project.create", "commandId": T3Server.id(), "projectId": project, "title": "Quick Chat",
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
        connection.onClose = { [weak self] in self?.finish("failed", error: "Quick Chat lost its connection to T3.") }
        self.connection = connection
        if let project {
            try await connection.call("launchThread", [
                "commandId": T3Server.id(), "threadId": thread, "projectId": project, "title": "Quick Chat",
                "modelSelection": selection, "runtimeMode": "full-access", "interactionMode": "default",
                "workspaceStrategy": ["type": "root"],
            ])
        }
        try await connection.call("subscribeThread", ["threadId": thread])
    }
}
