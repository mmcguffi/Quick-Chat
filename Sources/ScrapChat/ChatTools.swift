import Foundation

/// Leaves a chat's models with web search and the read-only tools in `FileTools`.
///
/// The tools that change files, run commands or use the user's accounts are taken away, not just forbidden.
/// Codex's file editor is the exception, as it has no switch. Its sandbox doesn't let it write, and T3 asks before
/// leaving the sandbox, which `T3Session` always declines. The same goes for a tool that turns up after an update.
struct ChatTools: Sendable {
    /// T3 would use this instead of the arguments below.
    static let overridingVariable = "T3CODE_CODEX_LAUNCH_ARGS"

    /// The chat's temporary folder. The model has no way to write here.
    let folder: URL
    /// The folder inside it that Claude Code and Codex work in.
    let workspace: URL
    private var helper: URL { folder.appending(path: "scrap-chat-files") }
    private var sharedList: URL { folder.appending(path: "shared.json") }
    private var servers: URL { folder.appending(path: "tools.json") }
    private var pictures: URL { folder.appending(path: "pictures") }

    // MARK: Sharing

    /// Where the model finds something that was shared.
    func location(of file: SharedFile) -> String? {
        file.path ?? (file.picture == nil ? nil : pictures.appending(path: file.id.uuidString + ".png").path)
    }

    /// Replaces what the chat can read.
    func share(_ files: [SharedFile]) throws {
        for file in files {
            guard let picture = file.picture, let path = location(of: file), !FileManager.default.fileExists(atPath: path) else { continue }
            try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
            try picture.write(to: URL(filePath: path))
        }
        let paths = files.compactMap(location).compactMap(FileAccess.canonical)
        try JSONEncoder().encode(paths).write(to: sharedList, options: .atomic)
    }

    func prepare() throws {
        guard let program = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
        // A link has a name of its own, so quitting "ScrapChat" leaves it to the chat. It also has no spaces.
        try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: program)
        try JSONSerialization.data(withJSONObject: ["mcpServers": [FileTools.server: ["command": helper.path, "args": arguments]]])
            .write(to: servers)
        // T3 gives Codex its own tools for starting threads, browsing and more, and replaces what the arguments say
        // about them. Codex merges in the settings of the folder it works in, so there they stay off.
        let settings = workspace.appending(path: ".codex")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try Data(Self.t3Servers.map { "[mcp_servers.\($0)]\nurl = \"http://127.0.0.1:9/\"\nenabled = false\n" }.joined().utf8)
            .write(to: settings.appending(path: "config.toml"))
        // Codex pays more attention to this than to what the tools say about themselves.
        try Data(FileTools.instructions.utf8).write(to: workspace.appending(path: "AGENTS.md"))
        try share([])
    }

    private static let t3Servers = ["t3-code", "t3-code-direct"]

    private var arguments: [String] { [FileTools.argument, sharedList.path] }

    // MARK: Limits

    /// The arguments T3 starts a provider's tool with. Nil if its other tools can't be ruled out.
    func arguments(for driver: String, program: String?, home: URL?) async -> String? {
        switch driver {
        case "claudeAgent": claude
        case "codex": await codex(program.flatMap { $0.isEmpty ? nil : $0 } ?? "codex", home)
        default: nil
        }
    }

    private var claude: String {
        [
            // Every built-in tool that isn't named here is gone.
            "--tools", "WebSearch,WebFetch",
            "--allowedTools", "WebSearch,WebFetch,mcp__\(FileTools.server)",
            // Leaves out the user's own servers and connectors, such as Gmail. T3's would still be there.
            "--strict-mcp-config", "--mcp-config", servers.path,
            "--disallowedTools", "mcp__t3-code",
        ].map(Self.quoted).joined(separator: " ")
    }

    private func codex(_ program: String, _ home: URL?) async -> String? {
        guard let others = await Self.codexServers(program, home) else { return nil }
        let off = ["shell_tool", "unified_exec", "view_image", "apps", "plugins", "browser_use", "computer_use", "in_app_browser",
                   "image_generation", "goals", "tool_suggest", "skill_mcp_dependency_install"]
        var servers = Dictionary(others.map { ($0, "{enabled=false}") }) { first, _ in first }
        let words = arguments.map(Self.literal).joined(separator: ",")
        // Codex would otherwise start without the tools when they take a moment, or only mention them in passing.
        servers[FileTools.server] = "{command=\(Self.literal(helper.path)),args=[\(words)],required=true,omit_tools_from=[\"code_mode\",\"deferred\"]}"
        let table = servers.sorted { $0.key < $1.key }.map { "\(Self.literal($0.key))=\($0.value)" }.joined(separator: ",")
        // Codex only reads a folder's settings if it is trusted. It can go by either spelling of the path.
        let trusted = Set([workspace.path, FileAccess.canonical(workspace.path) ?? workspace.path]).sorted()
            .map { "\(Self.literal($0))={trust_level=\"trusted\"}" }.joined(separator: ",")
        return (off.map { "features.\($0)=false" } + ["agents.enabled=false", "mcp_servers={\(table)}", "projects={\(trusted)}"]).map { "-c " + Self.quoted($0) }.joined(separator: " ")
    }

    /// The servers in the user's Codex settings, which have to be turned off one by one.
    private static func codexServers(_ program: String, _ home: URL?) async -> [String]? {
        struct Server: Decodable { let name: String }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = [program, "-c", "features.plugins=false", "mcp", "list", "--json"]
        process.environment = T3CLI.environment.merging(home.map { ["CODEX_HOME": $0.path] } ?? [:]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return nil }
        let data = await Task.detached { try? output.fileHandleForReading.readToEnd() }.value ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return (try? JSONDecoder().decode([Server].self, from: data))?.map(\.name)
    }

    /// Text in TOML, which JSON's strings also are.
    private static func literal(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    /// One argument for T3, which splits them the way a shell does.
    private static func quoted(_ argument: String) -> String { "'" + argument.replacing("'", with: #"'\''"#) + "'" }
}
