import Foundation

/// Runs T3 Code's command-line tool.
@MainActor
struct T3CLI {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    nonisolated private static let home = FileManager.default.homeDirectoryForCurrentUser
    /// T3 Code adds the first one. T3's own installer, which doesn't need the app, adds the second.
    private static var executable: URL? {
        [".t3/bin/t3", ".local/bin/t3"].map(home.appendingPathComponent)
            .first { FileManager.default.isExecutableFile(atPath: $0.path) && !isLeftover($0) }
    }

    /// Both are short scripts that run a program elsewhere, and they stay behind when it is removed.
    private static func isLeftover(_ launcher: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: launcher), let data = try? file.read(upToCount: 4096),
              let match = String(decoding: data, as: UTF8.self)
                .firstMatch(of: #/(?m)^(?:app=|exec )'((?:[^']|'\\'')+)'/#) else { return false }
        let program = match.1.replacingOccurrences(of: #"'\''"#, with: "'")
        return !FileManager.default.isExecutableFile(atPath: program)
    }

    /// The folder commands run in.
    let folder: URL
    /// Holds each command's input and output until it finishes.
    let temporary: URL

    static func checkInstalled() throws {
        guard executable != nil else {
            throw Failure("""
                Quick Chat needs T3’s command-line tool. Run this in Terminal, then try again:
                curl -fsSL https://t3.codes/install.sh | sh
                """)
        }
    }

    /// Adds the places where Claude Code and Codex are usually installed.
    nonisolated static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let path = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = [home.appendingPathComponent(".local/bin").path,
                               home.appendingPathComponent(".codex/bin").path,
                               "/opt/homebrew/bin", "/usr/local/bin", path].joined(separator: ":")
        return environment
    }

    func process(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = Self.executable ?? Self.home.appendingPathComponent(".t3/bin/t3")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = Self.environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    func run(_ arguments: [String], input: String? = nil) async throws -> Data {
        let call = temporary.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: call, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: call) }

        let process = process(arguments)
        if let input {
            let source = call.appendingPathComponent("input")
            try Data(input.utf8).write(to: source)
            process.standardInput = try FileHandle(forReadingFrom: source)
        }
        let output = call.appendingPathComponent("stdout")
        let errors = call.appendingPathComponent("stderr")
        try Data().write(to: output)
        try Data().write(to: errors)
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = try FileHandle(forWritingTo: errors)
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        let data = try Data(contentsOf: output)
        if status == 0 { return data }
        let detail = (try? String(contentsOf: errors, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        throw Failure(detail.flatMap { $0.isEmpty ? nil : String($0.suffix(650)) } ?? "T3 exited with status \(status).")
    }
}
