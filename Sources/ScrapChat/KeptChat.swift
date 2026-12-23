import Foundation

/// A finished chat saved for reopening. Only its text and the paths of shared files are stored, so T3's workspace can still be cleared.
struct KeptChat: Codable, Identifiable {
    struct Line: Codable {
        let text: String
        let fromUser: Bool
        let change: String?
        let seconds: Int?
        var stopped: Bool?
        /// The paths of what was shared with it.
        var files: [String]?
    }

    static let limit = 20

    let id: UUID
    let model: String?
    let effort: String?
    let lines: [Line]
    /// Missing from chats saved before they expired.
    var lastUsed: Date?
    /// When it was last sent a message, which is what the chats are ordered by. Missing from chats saved by earlier versions.
    var lastSent: Date?
    var fast: Bool?

    /// Kept chats are deleted this many hours after they were last open.
    func expires(after hours: Int) -> Date { (lastUsed ?? .now).addingTimeInterval(Double(hours) * 3_600) }

    /// The choices for how long chats are kept, in hours: from an hour to a week.
    static let keepHours = [1, 2, 4, 8, 12, 24, 48, 72, 120, 168]
    static let defaultKeepHours = 24

    /// "1 hour", "8 hours", "1 day", "3 days".
    static func duration(hours: Int) -> String {
        let (count, unit) = hours % 24 == 0 ? (hours / 24, "day") : (hours, "hour")
        return "\(count) \(unit)\(count == 1 ? "" : "s")"
    }

    /// The setting saved by earlier versions, in days, as the nearest choice no longer than it.
    static func savedKeepHours() -> Int {
        let defaults = UserDefaults.standard
        if let hours = defaults.object(forKey: "keepHours") as? Int { return hours }
        guard let days = defaults.object(forKey: "keepDays") as? Int else { return defaultKeepHours }
        defaults.removeObject(forKey: "keepDays")
        let hours = keepHours.last { $0 <= max(days, 1) * 24 } ?? defaultKeepHours
        defaults.set(hours, forKey: "keepHours")
        return hours
    }

    var title: String {
        Self.title(for: lines.first?.text ?? "", files: (lines.first?.files ?? []).map(SharedFile.init(saved:)))
    }

    static func title(for text: String, files: [SharedFile] = []) -> String {
        let words = (text.isEmpty ? files.map(\.name).joined(separator: ", ") : text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count > 44 ? words.prefix(43) + "…" : words
    }

    private static let folder = URL.applicationSupportDirectory.appending(path: "scrap chat")
    private static let file = folder.appending(path: "chats.json")

    static func load() -> [KeptChat] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let chats = (try? JSONDecoder().decode([KeptChat].self, from: data)) ?? []
        return chats.map { chat in
            var chat = chat
            chat.lastUsed = chat.lastUsed ?? .now
            chat.lastSent = chat.lastSent ?? chat.lastUsed
            return chat
        }
    }

    /// In the order they are listed. Saving none removes the file.
    static func save(_ chats: [KeptChat]) {
        do {
            if chats.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(chats).write(to: file, options: .atomic)
            // Each write replaces the file, so set these every time.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            var saved = file
            var values = URLResourceValues()
            // Deleted chats shouldn't live on in Time Machine.
            values.isExcludedFromBackup = true
            try saved.setResourceValues(values)
        } catch {
            NSLog("scrap chat couldn’t update its recent chats: %@", error.localizedDescription)
        }
    }

    /// A new T3 thread knows nothing of a reopened chat, so its first message carries the transcript.
    static func prompt(_ message: String?, after earlier: [Destination.Line]) -> String {
        guard !earlier.isEmpty else { return message ?? "" }
        let transcript = earlier.map { ($0.fromUser ? "User: " : "Assistant: ") + $0.text }.joined(separator: "\n\n")
        let next = message.map { "Continue naturally, without mentioning the transcript. My next message:\n\n" + $0 }
            ?? "I moved it here from scrap chat to keep it. Reply with one short line, then wait for my next message."
        return """
        We are continuing an earlier chat. This is the transcript so far:

        <transcript>
        \(transcript)
        </transcript>

        \(next)
        """
    }
}
