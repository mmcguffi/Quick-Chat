import Foundation

/// A finished chat saved for reopening. Only its text is stored, so T3's workspace can still be cleared.
struct KeptChat: Codable, Identifiable {
    struct Line: Codable {
        let text: String
        let fromUser: Bool
        let change: String?
        let seconds: Int?
        var stopped: Bool?
    }

    static let limit = 20
    /// Kept chats are deleted this long after they were last open.
    static let days = 7

    let id: UUID
    let model: String?
    let effort: String?
    let lines: [Line]
    /// Missing from chats saved before they expired.
    var lastUsed: Date?
    var fast: Bool?

    var expires: Date { (lastUsed ?? .now).addingTimeInterval(Double(Self.days) * 86_400) }

    var title: String {
        Self.title(for: lines.first?.text ?? "")
    }

    static func title(for text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count > 44 ? words.prefix(43) + "…" : words
    }

    private static let folder = URL.applicationSupportDirectory.appending(path: "Quick Chat")
    private static let file = folder.appending(path: "chats.json")

    static func load() -> [KeptChat] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let chats = (try? JSONDecoder().decode([KeptChat].self, from: data)) ?? []
        return chats.map { chat in
            var chat = chat
            chat.lastUsed = chat.lastUsed ?? .now
            return chat
        }
    }

    /// Newest first. Saving none removes the file.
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
            NSLog("Quick Chat couldn’t update its recent chats: %@", error.localizedDescription)
        }
    }

    /// A new T3 thread knows nothing of a reopened chat, so its first message carries the transcript.
    static func prompt(_ message: String?, after earlier: [(text: String, fromUser: Bool)]) -> String {
        guard !earlier.isEmpty else { return message ?? "" }
        let transcript = earlier.map { ($0.fromUser ? "User: " : "Assistant: ") + $0.text }.joined(separator: "\n\n")
        let next = message.map { "Continue naturally, without mentioning the transcript. My next message:\n\n" + $0 }
            ?? "I moved it here from Quick Chat to keep it. Reply with one short line, then wait for my next message."
        return """
        We are continuing an earlier chat. This is the transcript so far:

        <transcript>
        \(transcript)
        </transcript>

        \(next)
        """
    }
}
