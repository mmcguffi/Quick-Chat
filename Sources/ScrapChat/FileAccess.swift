import Foundation

/// What a chat can read: only what the user dropped into it, pasted or typed the path of.
enum FileAccess {
    static let home = canonical(NSHomeDirectory()) ?? NSHomeDirectory()

    /// The one true spelling of a path, without links, "..", or different capitals. Nil if nothing is there.
    static func canonical(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        let path = String(cString: real)
        let values = try? URL(filePath: path).resourceValues(forKeys: [.canonicalPathKey])
        return values?.canonicalPath ?? path
    }

    static func expand(_ path: String) -> String {
        path == "~" ? NSHomeDirectory() : path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
    }

    static func shorten(_ path: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Rules

    /// Too much to open at once, such as the home folder. Only the names directly inside can be listed.
    static func isBroad(_ path: String) -> Bool {
        path == "/" || path == home || home.hasPrefix(path + "/")
            || [home + "/Library", "/Library", "/System", "/Volumes", "/private", "/private/var", "/private/var/folders"].contains(path)
    }

    /// Folders that hold keys, wherever they are.
    private static let secretFolders: Set = [".ssh", ".aws", ".gnupg", ".kube", ".docker", ".azure", ".password-store", "keychains"]
    /// Sign-ins and other apps' chats, in the home folder.
    private static let secretPlaces = [".claude", ".claude.json", ".codex", ".cursor", ".t3/userdata", ".config/gh", ".config/gcloud",
                                       ".config/op", ".config/rclone", ".local/share/keyrings", ".cargo/credentials", ".cargo/credentials.toml"]
    /// The parts of the Library that hold the user's own files.
    private static let openLibrary: Set = ["mobile documents", "cloudstorage", "logs"]
    private static let secretNames: Set = [".netrc", ".npmrc", ".pypirc", ".pgpass", ".git-credentials", ".vault-token", ".boto", ".s3cfg",
                                           "credentials.json", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"]
    private static let secretKinds: Set = ["pem", "p12", "pfx", "p8", "ppk", "jks", "keystore", "kdbx", "keychain", "keychain-db"]

    /// Never opened, even when it is shared or inside a shared folder. This catches the usual places, not every secret.
    static func isSecret(_ path: String) -> Bool {
        let path = path.lowercased(), home = home.lowercased()
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: secretFolders.contains) { return true }
        if path.hasPrefix(home + "/") {
            let inside = String(path.dropFirst(home.count + 1))
            if secretPlaces.contains(where: { inside == $0 || inside.hasPrefix($0 + "/") }) { return true }
            let folders = inside.split(separator: "/")
            if folders.count > 1, folders[0] == "library", !openLibrary.contains(String(folders[1])) { return true }
        }
        guard let name = parts.last else { return false }
        if name == ".env" || name.hasPrefix(".env.") { return ![".env.example", ".env.sample", ".env.template"].contains(name) }
        return secretNames.contains(name) || secretKinds.contains((name as NSString).pathExtension)
            || name.hasPrefix(".") && name.hasSuffix("_history")
    }

    /// Whether the chat can read what is at this path, or list it. All paths are canonical.
    static func allows(_ path: String, shared: [String]) -> Bool {
        !isSecret(path) && shared.contains { path == $0 || !isBroad($0) && path.hasPrefix($0 + "/") }
    }

    // MARK: Paths in a message

    /// The files and folders a message names, such as "~/Downloads". Quotes and code don't count, as their text is often someone else's.
    static func mentions(in message: String) -> [String] {
        var found: [String] = []
        var fenced = false
        for line in message.prefix(20_000).split(whereSeparator: \.isNewline) {
            let start = line.drop(while: \.isWhitespace)
            if start.hasPrefix("```") || start.hasPrefix("~~~") {
                fenced.toggle()
                continue
            }
            if fenced || start.hasPrefix(">") { continue }
            var place = line.startIndex
            while place < line.endIndex {
                let before = place > line.startIndex ? line[line.index(before: place)] : " "
                guard "~/".contains(line[place]), before.isWhitespace || "\"'`(“‘".contains(before),
                      let (path, end) = path(in: line[place...], after: before) else {
                    place = line.index(after: place)
                    continue
                }
                if !found.contains(path) { found.append(path) }
                place = end
            }
        }
        return found
    }

    /// The longest path at the start of the text that exists. Names can have spaces, so the words after it could be part of it.
    private static func path(in text: Substring, after before: Character) -> (String, Substring.Index)? {
        guard text.hasPrefix("/") && !text.hasPrefix("//") || text.hasPrefix("~/")
            || text.trimmingCharacters(in: .whitespaces) == "~" else { return nil }
        let closing: [Character: Character] = ["\"": "\"", "'": "'", "`": "`", "“": "”", "‘": "’"]
        if let quote = closing[before], let end = text.firstIndex(of: quote) {
            return existing(text[..<end]).map { ($0, end) }
        }
        var ends = text.indices.filter { text[$0].isWhitespace }.prefix(12).map { $0 }
        if ends.count < 12 { ends.append(text.endIndex) }
        for end in ends.reversed() {
            var part = text[..<end]
            while true {
                if let path = existing(part) { return (path, part.endIndex) }
                guard let last = part.last, ".,;:!?)\"'`”’…".contains(last) else { break }
                part = part.dropLast()
            }
        }
        return nil
    }

    private static func existing(_ text: Substring) -> String? {
        let typed = expand(String(text))
        guard typed != "/", let path = canonical(typed) ?? canonical(typed.replacing(/\\(.)/) { $0.1 }), !isSecret(path) else { return nil }
        let kind = try? URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
        return kind?.isRegularFile == true || kind?.isDirectory == true ? path : nil
    }
}

/// Something the user shared with a chat.
struct SharedFile: Identifiable, Equatable {
    let id = UUID()
    let name: String
    /// Nil for a pasted picture, which isn't a file.
    let path: String?
    /// A pasted picture, as PNG. Gone once its chat has closed.
    let picture: Data?

    private init(name: String, path: String?, picture: Data?) {
        self.name = name
        self.path = path
        self.picture = picture
    }

    init(path: String) {
        self.init(name: path == FileAccess.home ? "~" : (path as NSString).lastPathComponent, path: path, picture: nil)
    }

    init(picture: Data) {
        self.init(name: "Pasted picture", path: nil, picture: picture)
    }

    /// As it was saved with a recent chat.
    init(saved: String) {
        if saved.hasPrefix("/") { self.init(path: saved) } else { self.init(name: saved, path: nil, picture: nil) }
    }
    var saved: String { path ?? name }

    var namesOnly: Bool { path.map(FileAccess.isBroad) ?? false }

    /// Tells the model, or the app a chat moves to, what came with a message.
    static func note(_ files: [SharedFile], at place: (SharedFile) -> String?) -> String {
        guard !files.isEmpty else { return "" }
        return "\n\n[Shared with this message:\n" + files.map { file in
            "- " + (place(file) ?? "\(file.name), which is no longer available")
        }.joined(separator: "\n") + "]"
    }
}
