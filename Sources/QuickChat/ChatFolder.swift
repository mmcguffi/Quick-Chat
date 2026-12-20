import Foundation

/// A chat's temporary folder, and what Claude Code and Codex saved elsewhere about the chat.
struct ChatFolder: Sendable {
    private static let prefix = "quick-chat-"
    private static var files: FileManager { .default }

    let url: URL
    var workspace: URL { url.appending(path: "workspace") }
    var t3: URL { url.appending(path: "t3") }
    /// Holds the ID of the Quick Chat process that uses the folder.
    private var owner: URL { url.appending(path: "owner") }
    private var closing: URL { url.appending(path: "closing") }
    private var name: String { url.lastPathComponent }
    var exists: Bool { Self.files.fileExists(atPath: url.path) }
    var isClosing: Bool { Self.files.fileExists(atPath: closing.path) }

    private init(url: URL) { self.url = url }

    static func create() throws -> ChatFolder {
        let folder = ChatFolder(url: files.temporaryDirectory.appending(path: prefix + UUID().uuidString))
        try files.createDirectory(at: folder.url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(String(getpid()).utf8).write(to: folder.owner)
        try files.createDirectory(at: folder.workspace, withIntermediateDirectories: false)
        return folder
    }

    /// The chat is over, so its folder can go once its backend has stopped.
    func markClosing() { _ = Self.files.createFile(atPath: closing.path, contents: nil) }

    /// Chats that an earlier run quit or crashed too soon to clear.
    static func leftovers() -> [ChatFolder] {
        let found = try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)
        return (found ?? []).filter { $0.lastPathComponent.hasPrefix(prefix) }.map(ChatFolder.init)
            .filter { $0.isClosing || $0.isAbandoned }
    }

    private var isAbandoned: Bool {
        guard let text = try? String(contentsOf: owner, encoding: .utf8), let process = pid_t(text) else { return false }
        return kill(process, 0) != 0 && errno == ESRCH
    }

    /// Stops a backend that outlived Quick Chat. Its command names this folder.
    func stopBackend() {
        guard Self.run("/usr/bin/pkill", ["-f", name]) else { return }
        for _ in 0..<50 where Self.run("/usr/bin/pgrep", ["-f", name]) { usleep(100_000) }
    }

    /// Deletes the chat everywhere on this Mac. The folder goes last, so a later run can finish the job.
    func delete() {
        let providers = Provider.all(in: t3)
        for provider in providers where provider.driver == "claudeAgent" { deleteFromClaude(provider) }
        for provider in providers where provider.driver == "codex" { deleteFromCodex(provider) }
        try? Self.files.removeItem(at: url)
    }

    // MARK: Claude Code and Codex

    /// Claude Code has a transcript folder for each workspace, and others named after the session.
    private func deleteFromClaude(_ provider: Provider) {
        for folder in matches(in: provider.home.appending(path: "projects")) {
            let sessions = Self.contents(of: folder).filter { $0.pathExtension == "jsonl" }
                .map { $0.deletingPathExtension().lastPathComponent }
            for session in sessions where UUID(uuidString: session) != nil {
                for kind in ["file-history", "session-env"] {
                    try? Self.files.removeItem(at: provider.home.appending(path: kind).appending(path: session))
                }
            }
            try? Self.files.removeItem(at: folder)
        }
        for folder in matches(in: URL(filePath: "/private/tmp/claude-\(getuid())")) { try? Self.files.removeItem(at: folder) }
    }

    /// Codex also copies its sessions into databases, which its own command clears.
    private func deleteFromCodex(_ provider: Provider) {
        let installed = (T3CLI.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/codex" }
        let programs = (provider.program.map { [$0] } ?? []) + installed.filter { Self.files.isExecutableFile(atPath: $0) }
        let saved = Self.files.enumerator(at: provider.home.appending(path: "sessions"), includingPropertiesForKeys: nil)
        for case let file as URL in saved ?? .init() where file.pathExtension == "jsonl" {
            // The first line starts with the session's ID and workspace.
            guard let handle = try? FileHandle(forReadingFrom: file), let start = try? handle.read(upToCount: 4096),
                  String(decoding: start, as: UTF8.self).contains(name + "/workspace\"") else { continue }
            let session = String(file.deletingPathExtension().lastPathComponent.suffix(36))
            guard UUID(uuidString: session) != nil else { continue }
            // An older copy of Codex may be installed too, and can't do this.
            _ = programs.contains { Self.run($0, ["delete", "--force", session], ["CODEX_HOME": provider.home.path]) }
            try? Self.files.removeItem(at: file)
        }
    }

    private func matches(in folder: URL) -> [URL] {
        Self.contents(of: folder).filter { $0.lastPathComponent.contains("-" + name + "-") }
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    @discardableResult
    private static func run(_ program: String, _ arguments: [String], _ extra: [String: String] = [:]) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.environment = T3CLI.environment.merging(extra) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Where a Claude or Codex account keeps its sessions.
    private struct Provider: Hashable {
        let driver: String
        let home: URL
        var program: String?

        /// The usual folders, and any that are set up in T3's provider settings.
        static func all(in t3: URL) -> Set<Provider> {
            let environment = ProcessInfo.processInfo.environment
            let user = environment["HOME"] ?? NSHomeDirectory()
            func home(_ path: String) -> URL { URL(filePath: path.hasPrefix("~") ? user + path.dropFirst() : path) }
            let usual = ["claudeAgent": home(environment["CLAUDE_CONFIG_DIR"] ?? "~/.claude"),
                         "codex": home(environment["CODEX_HOME"] ?? "~/.codex")]
            var found = Set(usual.map { Provider(driver: $0, home: $1) })
            let data = try? Data(contentsOf: t3.appending(path: "userdata/settings.json"))
            let settings = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            for (id, value) in settings?["providerInstances"] as? [String: [String: Any]] ?? [:] {
                let driver = value["driver"] as? String ?? id
                guard let usual = usual[driver], let config = value["config"] as? [String: Any] else { continue }
                func text(_ key: String) -> String? { (config[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
                let own = Provider(driver: driver, home: text("homePath").map(home) ?? usual, program: text("binaryPath"))
                found.insert(own)
            }
            return found
        }
    }
}
