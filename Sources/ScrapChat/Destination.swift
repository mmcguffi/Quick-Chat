import AppKit

/// An app that can take over a chat, to keep it for good.
enum Destination: String, CaseIterable {
    case t3, chatgpt, claude, cursor

    struct Line {
        let text: String
        let fromUser: Bool
    }

    var name: String {
        switch self {
        case .t3: "T3 Code"
        case .chatgpt: "ChatGPT"
        case .claude: "Claude"
        case .cursor: "Cursor"
        }
    }

    /// T3 Code confirms that it has the chat, so it can leave scrap chat. The others only confirm the link to it.
    var confirms: Bool { self == .t3 }
    var action: String { confirms ? "Move to \(name)" : "Continue in \(name)" }
    var progress: String { confirms ? "Moving to \(name)" : "Opening \(name)" }

    /// The app on this Mac, if it's there.
    @MainActor private var app: URL? {
        switch self {
        case .t3: T3Code.app
        case .chatgpt:
            // Its chats with Codex inside open by link. An older Codex app uses the same name for itself.
            Self.apps("com.openai.codex").max {
                Self.version($0).compare(Self.version($1), options: .numeric) == .orderedAscending
            }
        case .claude: Self.apps("com.anthropic.claudefordesktop").first
        case .cursor: Self.apps("com.todesktop.230313mzl4w4u92").first
        }
    }
    @MainActor static var installed: [Destination] { allCases.filter { $0.app != nil } }

    private static func apps(_ id: String) -> [URL] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
    }
    private static func version(_ app: URL) -> String {
        Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    // MARK: Asking in a message

    /// A message that only asks to move the chat. Nil for any other message.
    struct Request {
        /// Nil for the usual app.
        var app: Destination?
        /// The message to continue with there, which only T3 Code can be given.
        var next = ""
    }

    static func request(in message: String) -> Request? {
        if let match = message.wholeMatch(of: #/(?is)/t3(?:\s+(.*))?/#) {
            return Request(app: .t3, next: String(match.1 ?? ""))
        }
        for app in allCases where message.lowercased() == "/" + app.rawValue { return Request(app: app) }
        func asks(_ phrase: String) -> Bool {
            message.range(of: "^(?:please |can you |could you )*(?:\(phrase))(?: please)?[.!?]*$",
                          options: [.regularExpression, .caseInsensitive]) != nil
        }
        let chat = #"(?:this|it)(?: (?:chat|thread|conversation))?"#
        if asks("(?:move|send|turn|convert|transform|transfer|continue|open|make|put|save|promote) \(chat)(?: over)?"
            + " (?:in|into|to|a)(?: a)?(?: permanent| real)? t3(?: ?code)?(?: (?:thread|chat))?") { return Request(app: .t3) }
        // These names are also ordinary words, so only plain requests count.
        let names = [(Destination.chatgpt, "chat ?gpt|codex"), (.claude, "claude(?: desktop| code)?"), (.cursor, "cursor")]
        for (app, name) in names {
            if asks("(?:move|send|transfer|continue|open) \(chat)(?: over)? (?:in|into|to) (?:the )?(?:\(name))"
                + "(?: app)?") {
                return Request(app: app)
            }
        }
        return asks("make \(chat)(?: a)? permanent(?: (?:chat|thread))?") ? Request() : nil
    }

    // MARK: Handing over

    /// Gives the app the chat. Run what it returns to bring the chat up there.
    @MainActor
    func take(_ lines: [Line], title: String, saying next: String?, choice: ModelChoice) async throws -> () -> Void {
        if self == .t3 {
            let link = try await T3Code.start(title: title, message: KeptChat.prompt(next, after: lines), choice: choice)
            return { T3Code.show(link) }
        }
        guard let app else { throw T3CLI.Failure("\(name) isn’t installed.") }
        // Neither tool accepts an empty message, which a reply stopped early can be.
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let id = UUID().uuidString.lowercased()
        let folder = try Self.folder()
        let file: URL
        let links: [URL]
        switch self {
        case .chatgpt:
            file = try SessionFile.codex(lines, id: id, folder: folder)
            links = [URL(string: "codex://threads/" + id)!]
        case .claude:
            file = try SessionFile.claude(lines, title: title, id: id, folder: folder,
                                          model: choice.model.driver == "claudeAgent" ? choice.model.slug : nil)
            links = [URL(string: "claude://resume?session=" + id)!]
        default:
            file = try SessionFile.markdown(lines, title: title, id: id, folder: folder)
            // Cursor turns down links that hold a web address, many everyday words or much text.
            var link = URLComponents(string: "cursor://anysphere.cursor-deeplink/prompt")!
            link.queryItems = [URLQueryItem(name: "text", value: Self.cursorPrompt)]
            links = [file, link.url!]
        }
        let configuration = NSWorkspace.OpenConfiguration()
        do {
            for link in links {
                _ = try await NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration)
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return {}
    }

    static let cursorPrompt = "Read the open Markdown file. It is a chat I want to continue here. Then wait for my next message."

    /// These apps tie every chat to a folder, which has to stay.
    private static func folder() throws -> URL {
        let folder = URL.applicationSupportDirectory.appending(path: "scrap chat/Moved Chats")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder.resolvingSymlinksInPath()
    }
}

/// Writes a chat the way another tool saves its own, so it opens there as if it had started there.
enum SessionFile {
    private static var files: FileManager { .default }

    static func codex(_ lines: [Destination.Line], id: String, folder: URL) throws -> URL {
        let start = Date()
        func record(_ type: String, _ payload: [String: Any], _ place: Int = 0) -> [String: Any] {
            ["type": type, "timestamp": stamp(start, place), "payload": payload]
        }
        var records = [record("session_meta", [
            "id": id, "timestamp": stamp(start), "cwd": folder.path, "originator": "scrap chat", "cli_version": "0.179.0",
            "source": "vscode", "model_provider": "openai",
        ])]
        for (place, line) in lines.enumerated() {
            let content = ["type": line.fromUser ? "input_text" : "output_text", "text": line.text]
            let event = ["type": line.fromUser ? "user_message" : "agent_message", "message": line.text]
            records.append(record("response_item", ["type": "message", "role": line.fromUser ? "user" : "assistant",
                                                    "content": [content]], place))
            // Codex shows these and sends the model the ones above.
            records.append(record("event_msg", event, place))
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy/MM/dd"
        let time = DateFormatter()
        time.locale = day.locale
        time.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return try write(records, to: ModelCatalog.usualHome(of: "codex")
            .appending(path: "sessions/\(day.string(from: start))/rollout-\(time.string(from: start))-\(id).jsonl"))
    }

    static func claude(_ lines: [Destination.Line], title: String, id: String, folder: URL, model: String?) throws -> URL {
        let start = Date()
        var parent: Any = NSNull()
        var records: [[String: Any]] = []
        for (place, line) in lines.enumerated() {
            let message = UUID().uuidString.lowercased()
            records.append([
                "type": line.fromUser ? "user" : "assistant", "uuid": message, "parentUuid": parent, "sessionId": id,
                "cwd": folder.path, "timestamp": stamp(start, place), "version": "2.1.0", "userType": "external",
                "isSidechain": false,
                "message": line.fromUser ? ["role": "user", "content": line.text] : [
                    "id": "msg_" + message.replacing("-", with: ""), "type": "message", "role": "assistant",
                    "model": model ?? "claude-sonnet-5-5", "content": [["type": "text", "text": line.text]],
                    "stop_reason": "end_turn", "stop_sequence": NSNull(), "usage": ["input_tokens": 0, "output_tokens": 0],
                ] as [String: Any],
            ])
            parent = message
        }
        records.append(["type": "custom-title", "customTitle": title, "sessionId": id])
        // Claude Code names a folder's sessions after its path.
        let project = String(folder.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return try write(records, to: ModelCatalog.usualHome(of: "claudeAgent").appending(path: "projects/\(project)/\(id).jsonl"))
    }

    static func markdown(_ lines: [Destination.Line], title: String, id: String, folder: URL) throws -> URL {
        let text = "# \(title)\n\n" + lines.map { "## \($0.fromUser ? "Me" : "Assistant")\n\n\($0.text)\n" }.joined(separator: "\n")
        let name = title.replacing(/[\/:\p{Cc}]/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return try write(Data(text.utf8), to: folder.appending(path: "\(name.isEmpty ? "Chat" : name) \(id.prefix(4)).md"))
    }

    private static func write(_ records: [[String: Any]], to file: URL) throws -> URL {
        let lines = try records.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
        return try write(Data(lines.joined(separator: Data("\n".utf8))) + Data("\n".utf8), to: file)
    }

    private static func write(_ data: Data, to file: URL) throws -> URL {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .withoutOverwriting)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// Messages a moment apart, which keeps them in order.
    private static func stamp(_ start: Date, _ place: Int = 0) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(start.addingTimeInterval(Double(place) / 100))
    }
}
