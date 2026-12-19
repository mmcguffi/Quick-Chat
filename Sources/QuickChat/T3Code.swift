import AppKit

/// Turns a chat into a permanent thread in the T3 Code app.
@MainActor
enum T3Code {
    private struct Started: Decodable { let threadId: String }

    /// The same data folder T3's CLI uses when none is given.
    private static let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["T3CODE_HOME"]
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".t3").path)
    /// T3 Code files threads started here under "No project" and gives each its own folder.
    private static let scratch = home.appending(path: "scratch")
    private static var app: URL? {
        URL(string: "t3code://threads").flatMap(NSWorkspace.shared.urlForApplication(toOpen:))
    }
    /// Quick Chat can run on T3's command-line tool alone, with no T3 Code app to move chats to.
    static var isInstalled: Bool { app != nil }

    /// An app that is already open only needs time, and opening it again would bring it forward.
    private static var isRunning: Bool {
        guard let id = app.flatMap({ Bundle(url: $0)?.bundleIdentifier }) else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    /// The text after "/t3", or empty for a message that only asks to move the chat. Nil for any other message.
    static func request(in message: String) -> String? {
        if let match = message.wholeMatch(of: #/(?is)/t3(?:\s+(.*))?/#) { return String(match.1 ?? "") }
        let chat = #"(?:this|it)(?: (?:chat|thread|conversation))?"#
        let phrases = [
            "(?:move|send|turn|convert|transform|transfer|continue|open|make|put|save|promote) \(chat)(?: over)?"
                + " (?:in|into|to|a)(?: a)?(?: permanent| real)? t3(?: ?code)?(?: (?:thread|chat))?",
            "make \(chat)(?: a)? permanent(?: (?:chat|thread))?",
        ]
        let asks = phrases.contains { phrase in
            message.range(of: "^(?:please |can you |could you )*\(phrase)(?: please)?[.!?]*$",
                          options: [.regularExpression, .caseInsensitive]) != nil
        }
        return asks ? "" : nil
    }

    /// Starts the thread and returns a link that opens it.
    static func start(title: String, message: String, choice: ModelChoice) async throws -> URL? {
        try T3CLI.checkInstalled()
        let temporary = FileManager.default.temporaryDirectory.appending(path: "quick-chat-move-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let cli = T3CLI(folder: temporary, temporary: temporary)

        var command = ["thread", "start", "--json", "--title", title, "--provider", choice.model.provider,
                       "--model", choice.model.slug]
        for option in choice.options { command += ["--option", "\(option.id)=\(option.value)"] }
        command += [scratch.path, "-"]

        let deadline = Date().addingTimeInterval(20)
        var openedApp = false
        var addedProject = false
        while true {
            do {
                let started = try JSONDecoder().decode(Started.self, from: try await cli.run(command, input: message))
                return link(to: started.threadId)
            } catch let failure as T3CLI.Failure {
                // Both of these fail before a thread exists, so trying again can't make two.
                let reason = failure.localizedDescription
                if reason.contains("No running T3 Code server") || reason.contains("Could not reach the T3 Code server") {
                    guard Date() < deadline else { throw failure }
                    if !openedApp, !isRunning, let app {
                        openedApp = true
                        let quietly = NSWorkspace.OpenConfiguration()
                        quietly.activates = false
                        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: quietly)
                    }
                    try await Task.sleep(for: .milliseconds(500))
                } else if reason.contains("No T3 Code project matches"), !addedProject {
                    // T3 Code adds this folder itself once a chat without a project is started there.
                    addedProject = true
                    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                    _ = try await cli.run(["project", "add", "--title", "No project", scratch.path])
                } else {
                    throw failure
                }
            }
        }
    }

    static func link(to thread: String) -> URL? {
        let file = home.appending(path: "userdata/environment-id")
        guard let environment = try? String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !environment.isEmpty else { return nil }
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let parts = [environment, thread].compactMap { $0.addingPercentEncoding(withAllowedCharacters: plain) }
        return URL(string: "t3code://threads/" + parts.joined(separator: "/"))
    }

    /// Opens the thread, or just the app when it has no link.
    static func show(_ link: URL?) {
        if let link, NSWorkspace.shared.open(link) { return }
        if let app { NSWorkspace.shared.open(app) }
    }
}
