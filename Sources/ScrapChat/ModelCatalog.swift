import Foundation

struct ChatModel: Identifiable, Hashable {
    struct Effort: Decodable, Hashable {
        let id: String
        let label: String
        let isDefault: Bool?
    }

    /// T3's setting for quicker, costlier answers. Codex names its tiers, the others just turn it on or off.
    struct Speed: Hashable {
        let option: String
        var normalTier: String?
        var fastTier: String?
    }

    let provider: String
    /// The tool that runs it. Several providers can use the same one, with their own accounts.
    let driver: String
    let providerName: String
    let slug: String
    let name: String
    let legacy: Bool
    let effortOption: String?
    let efforts: [Effort]
    /// Nil when the model has only one speed.
    var speed: Speed?
    /// When the provider's used-up allowance returns. Nil while the model is usable.
    let limitedUntil: Date?

    var id: String { provider + "/" + slug }

    /// The provider's icon already says which family this is.
    var shortName: String {
        for family in ["Claude ", "GPT-", "Gemini "] where name.hasPrefix(family) {
            return String(name.dropFirst(family.count))
        }
        return name
    }

    func effort(preferring saved: String) -> Effort? {
        efforts.first { $0.id == saved } ?? efforts.first { $0.isDefault == true } ?? efforts.first
    }
}

/// A model with the settings to run it with.
struct ModelChoice: Hashable {
    let model: ChatModel
    let effort: ChatModel.Effort?
    let fast: Bool

    /// The settings as T3 names them.
    var options: [(id: String, value: Any)] {
        var options: [(id: String, value: Any)] = []
        if let option = model.effortOption, let effort { options.append((option, effort.id)) }
        if let speed = model.speed {
            options.append((speed.option, (fast ? speed.fastTier : speed.normalTier) ?? fast))
        }
        return options
    }
}

/// scrap chat's own providers and models, kept in the same format T3 uses.
enum ModelCatalog {
    private struct Provider: Decodable {
        struct Auth: Decodable { let status: String? }
        struct Limits: Decodable {
            struct Window: Decodable {
                let kind: String?
                let usedPercent: Double?
                let resetsAt: String?
            }
            let windows: [Window]?
        }
        struct Model: Decodable {
            struct Capabilities: Decodable { let optionDescriptors: [Option]? }
            struct Option: Decodable {
                let id: String
                let type: String?
                let options: [ChatModel.Effort]?

                var speed: ChatModel.Speed? {
                    if id == "fastMode", type == "boolean" { return .init(option: id) }
                    guard id == "serviceTier", let options,
                          let fast = options.first(where: { ["fast", "priority"].contains($0.id) || $0.label == "Fast" }),
                          let normal = options.first(where: { $0.isDefault == true }), normal != fast else { return nil }
                    return .init(option: id, normalTier: normal.id, fastTier: fast.id)
                }
            }
            let slug: String
            let name: String
            let isLegacy: Bool?
            let capabilities: Capabilities?
        }

        let instanceId: String
        private let driver: String?
        var tool: String { driver ?? instanceId }
        let displayName: String
        let enabled: Bool
        let installed: Bool
        let auth: Auth?
        let usageLimits: Limits?
        let models: [Model]
    }

    private struct Settings: Decodable {
        struct Favorite: Decodable {
            let provider: String
            let model: String
        }
        let favorites: [Favorite]?
    }

    private static let home = URL.applicationSupportDirectory.appending(path: "scrap chat/T3")
    private static let settings = home.appending(path: "userdata/settings.json")
    private static let caches = home.appending(path: "caches")

    /// Default models, quickest first. Sonnet finishes typical answers soonest because it also keeps them short.
    private static let quick = ["claude-sonnet-5-5", "claude-haiku-5-5", "gpt-6-luna"]
    static let defaultEffort = "low"

    /// Stands in until T3 has reported its models.
    private static let fallback = ChatModel(provider: "claudeAgent", driver: "claudeAgent", providerName: "Claude", slug: quick[0],
                                            name: "Claude Sonnet 5.5", legacy: false, effortOption: "effort",
                                            efforts: [.init(id: defaultEffort, label: "Low", isDefault: true)],
                                            limitedUntil: nil)

    /// The quickest model that can be used right now.
    static func preferred(in models: [ChatModel]) -> ChatModel {
        let usable = models.filter { $0.limitedUntil == nil }
        return quick.lazy.compactMap { slug in usable.first { $0.slug == slug } }.first
            ?? usable.first { !$0.legacy } ?? models.first { !$0.legacy } ?? models.first ?? fallback
    }

    /// Where the settings window's server keeps its data.
    static func createHome() throws -> URL {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return home
    }

    /// Starts with the providers, favorites and models from T3 Code, if it is there. Later changes stay separate.
    static func importFromT3Code() {
        let t3 = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".t3")
        guard !FileManager.default.fileExists(atPath: settings.path),
              let data = try? Data(contentsOf: t3.appending(path: "userdata/settings.json")),
              let found = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (try? createHome()) != nil else { return }
        write(found.filter { ["providerInstances", "favorites"].contains($0.key) }, to: home)
        update(from: t3)
    }

    static func providers() -> NSDictionary? {
        guard let data = try? Data(contentsOf: settings),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return saved["providerInstances"] as? NSDictionary ?? [:]
    }

    private static func expand(_ path: String) -> URL {
        let user = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        return URL(filePath: path.hasPrefix("~") ? user + path.dropFirst() : path)
    }

    /// Where Claude Code or Codex keeps its sessions unless told otherwise.
    static func usualHome(of driver: String) -> URL {
        let environment = ProcessInfo.processInfo.environment
        return driver == "codex" ? expand(environment["CODEX_HOME"] ?? "~/.codex")
            : expand(environment["CLAUDE_CONFIG_DIR"] ?? "~/.claude")
    }

    /// Where Claude Code and Codex keep their sessions: the usual places, and any set up in T3's settings.
    static func accounts() -> Set<Account> {
        var found = Set(Account.tools.keys.map { Account(driver: $0, home: usualHome(of: $0)) })
        for (id, value) in providers() as? [String: [String: Any]] ?? [:] {
            let driver = value["driver"] as? String ?? id
            guard Account.tools[driver] != nil, let config = value["config"] as? [String: Any] else { continue }
            func text(_ key: String) -> String? { (config[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            found.insert(Account(driver: driver, home: text("homePath").map(expand) ?? usualHome(of: driver), program: text("binaryPath")))
        }
        return found
    }

    /// Gives a chat's backend the same providers, and the keys saved for them. Those that could keep copies
    /// of a chat are turned off, and the others get only scrap chat's own tools.
    static func copySettings(to backend: URL, tools: ChatTools) async throws {
        let userdata = backend.appending(path: "userdata")
        try FileManager.default.createDirectory(at: userdata, withIntermediateDirectories: true)
        var providers = providers() as? [String: [String: Any]] ?? [:]
        // T3 adds these by itself when they are missing, with all of their tools.
        for driver in Account.tools.keys where providers[driver] == nil { providers[driver] = ["driver": driver] }
        for (id, value) in providers {
            let driver = value["driver"] as? String ?? id
            var config = value["config"] as? [String: Any] ?? [:]
            let limits = Account.tools[driver] == nil ? nil : await tools.arguments(
                for: driver, program: config["binaryPath"] as? String, home: (config["homePath"] as? String).flatMap { $0.isEmpty ? nil : expand($0) })
            if let limits {
                // Replaces the user's own arguments, as those could bring tools back.
                config["launchArgs"] = limits
                providers[id]?["config"] = config
                providers[id]?["environment"] = (value["environment"] as? [[String: Any]])?.filter {
                    $0["name"] as? String != ChatTools.overridingVariable
                }
            } else {
                providers[id]?["enabled"] = false
            }
        }
        try JSONSerialization.data(withJSONObject: ["providerInstances": providers])
            .write(to: userdata.appending(path: "settings.json"), options: .atomic)
        let secrets = home.appending(path: "userdata/secrets")
        if FileManager.default.fileExists(atPath: secrets.path) {
            try FileManager.default.createSymbolicLink(at: userdata.appending(path: "secrets"), withDestinationURL: secrets)
        }
    }

    private static func write(_ settings: [String: Any], to home: URL) {
        let userdata = home.appending(path: "userdata")
        try? FileManager.default.createDirectory(at: userdata, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: settings)
            .write(to: userdata.appending(path: "settings.json"), options: .atomic)
    }

    /// Each T3 server checks its providers when it starts and writes down the models they offer.
    static func update(from server: URL) { update(from: server) { _ in true } }

    /// Some providers are only turned off in chats.
    static func update(fromChat backend: URL) { update(from: backend) { Account.tools[$0.tool] != nil } }

    private static func update(from server: URL, where wanted: (Provider) -> Bool) {
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        for (file, provider) in reported(in: server.appending(path: "caches")) where !provider.models.isEmpty && wanted(provider) {
            try? Data(contentsOf: file).write(to: caches.appending(path: file.lastPathComponent), options: .atomic)
        }
    }

    private static func usable() -> [Provider] {
        reported(in: caches).map(\.provider)
            .filter { $0.enabled && $0.installed && $0.auth?.status != "unauthenticated" && !$0.models.isEmpty }
            .sorted { $0.displayName < $1.displayName }
    }

    /// Providers that are set up but not offered, as scrap chat can't delete what they save.
    static func unsupported() -> [String] { usable().filter { Account.tools[$0.tool] == nil }.map(\.displayName) }

    private static func reported(in folder: URL) -> [(file: URL, provider: Provider)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? JSONDecoder().decode(Provider.self, from: Data(contentsOf: file))).map { (file, $0) }
        }
    }

    /// T3 still lists Fast Mode for these. Anthropic has ended it for the older ones, and Fable 5.2
    /// only uses it once it is turned on inside Claude Code. https://code.claude.com/docs/en/fast-mode
    private static let withoutFast: Set = ["claude-fable-5-2", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6",
                                           "claude-opus-4-5"]

    static func load() -> [ChatModel] {
        let models = usable().filter { Account.tools[$0.tool] != nil }.flatMap { provider in
            let limit = limitReset(provider.usageLimits)
            return provider.models.map { model in
                let options = model.capabilities?.optionDescriptors ?? []
                let effort = options.first { ["effort", "reasoningEffort"].contains($0.id) }
                return ChatModel(provider: provider.instanceId, driver: provider.tool, providerName: provider.displayName,
                                 slug: model.slug, name: displayName(model.name), legacy: model.isLegacy == true,
                                 effortOption: effort?.id, efforts: effort?.options ?? [],
                                 speed: withoutFast.contains(model.slug) ? nil : options.lazy.compactMap(\.speed).first,
                                 limitedUntil: limit)
            }
        }
        return models.isEmpty ? [fallback] : models
    }

    static func favorites() -> [String] {
        guard let data = try? Data(contentsOf: settings),
              let saved = try? JSONDecoder().decode(Settings.self, from: data) else { return [] }
        return saved.favorites?.map { $0.provider + "/" + $0.model } ?? []
    }

    private static func limitReset(_ limits: Provider.Limits?) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return limits?.windows?
            .filter { ["session", "weekly"].contains($0.kind) && ($0.usedPercent ?? 0) >= 100 }
            .compactMap { $0.resetsAt.flatMap(parser.date) }
            .filter { $0 > Date() }
            .max()
    }

    /// Codex reports "GPT-6.2-Sol" for some models and "GPT-6.1 Terra" for others.
    private static func displayName(_ name: String) -> String {
        guard name.hasPrefix("GPT-") else { return name }
        return "GPT-" + name.dropFirst(4).replacingOccurrences(of: "-", with: " ")
    }
}
