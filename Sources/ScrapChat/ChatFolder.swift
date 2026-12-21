import Foundation

/// An account whose saved sessions scrap chat knows how to delete.
struct Account: Codable, Hashable, Sendable {
    /// T3's names for the tools. Models of any other tool aren't offered, as it could keep copies of a chat.
    static let tools = ["claudeAgent": "Claude Code", "codex": "Codex"]

    let driver: String
    let home: URL
    var program: String?
}

/// A chat's temporary folder, and what Claude Code and Codex saved elsewhere about the chat.
///
/// A record of each chat is written before its backend starts. It goes only once every copy is gone,
/// so a crash, a restart or a change in one of those tools can't leave one behind unnoticed.
struct ChatFolder: Sendable {
    struct Problem: Sendable {
        let folder: ChatFolder
        let reasons: [String]
    }

    private struct Record: Codable {
        let process: pid_t
        let run: UUID
        let started: Date
        let accounts: Set<Account>
        /// The tools that replied in this chat, which must have saved something.
        var used: Set<String> = []
        /// What each tool calls its part of the chat. Noted before deleting, so a second try still knows.
        var sessions: [String: Set<String>] = [:]
        var closed = false
        var problems: [String] = []
    }

    static let problemsChanged = Notification.Name("ScrapChatProblemsChanged")
    private static let run = UUID()
    private static let records = URL.applicationSupportDirectory.appending(path: "scrap chat/Open Chats")
    /// Deletes one chat at a time.
    private static let queue = DispatchQueue(label: "Deleting chats", qos: .utility)
    private static var files: FileManager { .default }

    let name: String
    var url: URL { Self.files.temporaryDirectory.appending(path: name) }
    var workspace: URL { url.appending(path: "workspace") }
    var t3: URL { url.appending(path: "t3") }
    private var file: URL { Self.records.appending(path: name + ".json") }

    static func create(accounts: Set<Account>) throws -> ChatFolder {
        let folder = ChatFolder(name: "scrap-chat-" + UUID().uuidString)
        try files.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try folder.save(Record(process: getpid(), run: run, started: .now, accounts: accounts))
        try files.createDirectory(at: folder.url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try files.createDirectory(at: folder.workspace, withIntermediateDirectories: false)
        return folder
    }

    // MARK: Record

    private var record: Record? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    private func save(_ record: Record) throws { try JSONEncoder().encode(record).write(to: file, options: .atomic) }

    private func update(_ change: (inout Record) -> Void) {
        guard var record else { return }
        change(&record)
        try? save(record)
    }

    func markUsed(_ driver: String) {
        if record?.used.contains(driver) == false { update { $0.used.insert(driver) } }
    }

    /// The chat is over, so it can be deleted once its backend has stopped.
    func markClosed() { update { $0.closed = true } }
    var isClosed: Bool { record?.closed != false }
    /// Deleted, or as far as it can be for now.
    var isSettled: Bool { record?.problems.isEmpty != true }

    private static func all() -> [ChatFolder] {
        ((try? files.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.map { ChatFolder(name: $0.deletingPathExtension().lastPathComponent) }
    }

    static func problems() -> [Problem] {
        all().compactMap { folder in
            guard let reasons = folder.record?.problems, !reasons.isEmpty else { return nil }
            return Problem(folder: folder, reasons: reasons)
        }
    }

    /// Chats that an earlier run quit or crashed too soon to delete, and those that had problems.
    static func leftovers() -> [ChatFolder] {
        all().filter { folder in
            guard let record = folder.record else { return false }
            return !record.problems.isEmpty || record.run != run && !isScrapChat(record.process)
        }
    }

    /// Another copy of scrap chat could be using the chat. After a restart, its number can belong to any program.
    private static func isScrapChat(_ process: pid_t) -> Bool {
        guard process != getpid() else { return false }
        var path = [UInt8](repeating: 0, count: 4096)
        let length = Int(proc_pidpath(process, &path, UInt32(path.count)))
        let program = String(decoding: path.prefix(max(length, 0)), as: UTF8.self)
        return URL(filePath: program).lastPathComponent == Bundle.main.executableURL?.lastPathComponent
    }

    /// Stops warning about the chat, without deleting more of it.
    func forget() {
        try? Self.files.removeItem(at: file)
        NotificationCenter.default.post(name: Self.problemsChanged, object: nil)
    }

    // MARK: Deleting

    /// Deletes the chat everywhere on this Mac, and checks that it is gone. This takes a moment.
    func delete() {
        Self.queue.sync {
            guard var record else { return }
            let hadProblems = !record.problems.isEmpty
            stopBackend()
            try? Self.files.removeItem(at: url)
            for attempt in 1...3 {
                record.problems = clear(&record)
                if record.problems.isEmpty { break }
                // Something may have been writing still, or using a database.
                if attempt < 3 { sleep(1) }
            }
            if record.problems.isEmpty { try? Self.files.removeItem(at: file) } else { try? save(record) }
            if !record.problems.isEmpty || hadProblems { NotificationCenter.default.post(name: Self.problemsChanged, object: nil) }
        }
    }

    /// Waits for what is left of the backend, which could still save something, and stops it if it doesn't finish.
    private func stopBackend() {
        for signal in [0, SIGTERM, SIGKILL] {
            for process in processes { kill(process, signal) }
            for _ in 0..<20 where !processes.isEmpty { usleep(100_000) }
        }
    }

    /// The programs that are working in this folder.
    private var processes: [pid_t] {
        var found = [pid_t](repeating: 0, count: 8192)
        let length = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &found, Int32(found.count * MemoryLayout<pid_t>.size))
        return found.prefix(max(0, Int(length)) / MemoryLayout<pid_t>.size).filter { process in
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard process > 0, process != getpid(),
                  proc_pidinfo(process, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return false }
            let folder = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return (folder + "/").contains("/\(name)/")
        }
    }

    /// Returns what went wrong.
    private func clear(_ record: inout Record) -> [String] {
        var problems: [String] = []
        if Self.files.fileExists(atPath: url.path) { problems.append("Its temporary folder is still there: \(url.path)") }
        for (driver, tool) in Account.tools.sorted(by: { $0.key < $1.key }) {
            var failed: Set<String> = []
            var left: [String] = []
            for account in record.accounts where account.driver == driver {
                let found = driver == "codex" ? codexSessions(in: account.home, since: record.started)
                    : claudeSessions(in: account.home)
                record.sessions[driver, default: []].formUnion(found)
                try? save(record)
                // Codex also copies its sessions into databases that it shares with every other chat.
                if driver == "codex" { failed.formUnion(found.filter { !Self.deleteFromCodex($0, account) }) }
                let sessions = record.sessions[driver, default: []].subtracting(failed)
                left += sweep(account.home, sessions: sessions, since: record.started)
            }
            if driver == "claudeAgent" {
                for folder in Self.contents(of: URL(filePath: "/private/tmp/claude-\(getuid())")) where isOwn(folder, []) {
                    if !Self.remove(folder) { left.append(folder.path) }
                }
            }
            if !failed.isEmpty { problems.append("\(tool) couldn’t delete its copy.") }
            if !left.isEmpty { problems.append("\(tool) kept something in:\n" + left.sorted().joined(separator: "\n")) }
            if record.used.contains(driver), record.sessions[driver]?.isEmpty != false {
                problems.append("\(tool) didn’t save it in the usual place, so there may be a copy elsewhere.")
            }
        }
        return problems
    }

    /// Claude Code has a folder for each workspace, with a transcript named after each session.
    private func claudeSessions(in home: URL) -> Set<String> {
        let folders = Self.contents(of: home.appending(path: "projects").resolvingSymlinksInPath()).filter { isOwn($0, []) }
        return Set(folders.flatMap(Self.contents).filter { $0.pathExtension == "jsonl" }
            .map { $0.deletingPathExtension().lastPathComponent }.filter { UUID(uuidString: $0) != nil })
    }

    /// The first line of a Codex session has its ID and workspace.
    private func codexSessions(in home: URL, since start: Date) -> Set<String> {
        struct Line: Decodable {
            struct Payload: Decodable {
                let id: String
                let cwd: String
            }
            let payload: Payload
        }
        var found: Set<String> = []
        for folder in ["sessions", "archived_sessions"] {
            for file in Self.newFiles(in: home.appending(path: folder).resolvingSymlinksInPath(), since: start) {
                guard let line = Self.start(of: file, 1 << 20)?.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first,
                      let session = try? JSONDecoder().decode(Line.self, from: line).payload,
                      session.cwd.hasSuffix("/\(name)/workspace"), UUID(uuidString: session.id) != nil else { continue }
                found.insert(session.id)
            }
        }
        return found
    }

    private static func deleteFromCodex(_ session: String, _ account: Account) -> Bool {
        // An older copy of Codex may be installed too, and can't do this.
        let installed = (T3CLI.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/codex" }
        return ([account.program].compactMap { $0 } + installed).contains {
            files.isExecutableFile(atPath: $0)
                && run($0, ["delete", "--force", session], ["CODEX_HOME": account.home.path])
        }
    }

    /// Deletes what is named after this chat or its sessions, wherever the tool put it. Files that only mention
    /// the chat could belong to others, so those stay and are returned.
    private func sweep(_ home: URL, sessions: Set<String>, since start: Date) -> [String] {
        let home = home.resolvingSymlinksInPath()
        let linked = Self.contents(of: home).filter { (try? Self.files.destinationOfSymbolicLink(atPath: $0.path)) != nil }
        var left: [String] = []
        for root in [home] + linked.map({ $0.resolvingSymlinksInPath() }) {
            let items = Self.files.enumerator(at: root, includingPropertiesForKeys: Self.keys)
            for case let item as URL in items ?? .init() {
                if isOwn(item, sessions) {
                    items?.skipDescendants()
                    if !Self.remove(item) { left.append(item.path) }
                } else if Self.isFile(item, createdSince: start), mentionsWorkspace(item) {
                    left.append(item.path)
                }
            }
        }
        return left
    }

    /// Both IDs are random, so nothing else has them in its name.
    private func isOwn(_ item: URL, _ sessions: Set<String>) -> Bool {
        let item = item.lastPathComponent
        return item.contains(name) || sessions.contains { item.contains($0) }
    }

    /// Tools note the workspace near the start of what they save.
    private func mentionsWorkspace(_ file: URL) -> Bool {
        // Journals of databases that are shared with other chats, which the tool has just cleared itself.
        guard !["-wal", "-shm", "-journal"].contains(where: file.path.hasSuffix) else { return false }
        return Self.start(of: file, 1 << 16)?.range(of: Data("\(name)/workspace".utf8)) != nil
    }

    // MARK: Files

    private static let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey]

    private static func isFile(_ item: URL, createdSince start: Date) -> Bool {
        guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return false }
        return values.creationDate.map { $0 >= start } ?? true
    }

    private static func newFiles(in folder: URL, since start: Date) -> [URL] {
        files.enumerator(at: folder, includingPropertiesForKeys: keys)?.compactMap { $0 as? URL }
            .filter { isFile($0, createdSince: start) } ?? []
    }

    private static func start(of file: URL, _ length: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: length)
    }

    private static func remove(_ item: URL) -> Bool {
        try? files.removeItem(at: item)
        return !files.fileExists(atPath: item.path)
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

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
}
