import AppKit
import CryptoKit
import SwiftUI

struct AppRelease: Decodable, Sendable {
    private struct Asset: Decodable {
        let name: String
        let digest: String?
    }

    static let repository = "https://github.com/mmcguffi/scrap-chat"
    static let latest = URL(string: "https://api.github.com/repos/mmcguffi/scrap-chat/releases/latest")!
    static let releases = URL(string: "\(repository)/releases/latest")!

    private let tagName: String

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
    private let assets: [Asset]

    var version: Int? {
        guard let number = Int(tagName.dropFirst()), number > 0, tagName == "v\(number)" else { return nil }
        return number
    }

    func archive(for version: Int) throws -> (URL, String) {
        let name = "scrap-chat-\(version).zip"
        guard self.version == version, let asset = assets.first(where: { $0.name == name }),
              let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71 else {
            throw UpdateError.missingArchive
        }
        // Only download the expected asset from the same repository as the release metadata.
        return (URL(string: "\(Self.repository)/releases/download/v\(version)/\(name)")!, digest)
    }
}

private enum UpdateError: LocalizedError {
    case release, missingArchive, download, digest, bundle, signature, location

    var errorDescription: String? {
        switch self {
        case .release: "Couldn’t check GitHub for updates."
        case .missingArchive: "This release has no verified app download."
        case .download: "Couldn’t download the update."
        case .digest: "The download didn’t match the release checksum."
        case .bundle: "The download didn’t contain the expected app."
        case .signature: "The downloaded app failed signature verification."
        case .location: "Move the app to a writable Applications folder to update it."
        }
    }
}

struct PreparedUpdate: Sendable {
    let folder: URL
    let app: URL

    static func prepare(archive: URL, digest: String, version: Int, identifier: String) throws -> Self {
        let contents = try Data(contentsOf: archive, options: .mappedIfSafe)
        let checksum = SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:\(checksum)" else { throw UpdateError.digest }

        let fm = FileManager.default
        let folder = try makeFolder(in: fm.temporaryDirectory)
        do {
            let extract = Process()
            extract.executableURL = URL(filePath: "/usr/bin/ditto")
            extract.arguments = ["-x", "-k", archive.path, folder.path]
            extract.standardError = FileHandle.nullDevice
            try extract.run()
            extract.waitUntilExit()
            let app = folder.appendingPathComponent("scrap chat.app", isDirectory: true)
            guard extract.terminationStatus == 0,
                  try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  let bundle = Bundle(url: app), bundle.bundleIdentifier == identifier,
                  AppVersion.number(bundle.infoDictionary ?? [:]) == version,
                  bundle.executableURL?.lastPathComponent == "ScrapChat" else { throw UpdateError.bundle }

            let verify = Process()
            verify.executableURL = URL(filePath: "/usr/bin/codesign")
            verify.arguments = ["--verify", "--strict", app.path]
            verify.standardError = FileHandle.nullDevice
            try verify.run()
            verify.waitUntilExit()
            guard verify.terminationStatus == 0 else { throw UpdateError.signature }
            return Self(folder: folder, app: app)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    static func makeFolder(in parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent(".scrap-chat-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    func install(at destination: URL) throws -> FileHandle {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        guard destination.pathExtension == "app", fm.isWritableFile(atPath: parent.path),
              fm.isWritableFile(atPath: destination.path) else { throw UpdateError.location }
        let staging = try Self.makeFolder(in: parent)
        defer { try? fm.removeItem(at: staging) }
        let replacement = staging.appendingPathComponent(app.lastPathComponent)
        try fm.copyItem(at: app, to: replacement)

        // Launch only after the old app has finished its normal shutdown and closed the pipe.
        let pipe = Pipe()
        let reopen = Process()
        reopen.executableURL = URL(filePath: "/bin/sh")
        reopen.arguments = ["-c", """
            if read -r command && [ "$command" = restart ]; then
                read -r unused
                /usr/bin/open -n "$1"
            fi
            """, "scrap-chat-update", destination.path]
        reopen.standardInput = pipe
        try reopen.run()
        let writer = pipe.fileHandleForWriting

        // Both paths are on the same volume. Failure leaves the installed app in place.
        guard renamex_np(replacement.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? writer.close()
            throw error
        }
        writer.write(Data("restart\n".utf8))
        return writer
    }
}

@MainActor
final class AppUpdates: ObservableObject {
    static let shared = AppUpdates()

    enum State {
        case idle, checking(hadUpdate: Bool), current, available(AppRelease, Int), downloading, ready(PreparedUpdate), restarting

        var showsUpdate: Bool {
            switch self {
            case .idle, .current: false
            case .checking(let hadUpdate): hadUpdate
            case .available, .downloading, .ready, .restarting: true
            }
        }
    }

    @Published private(set) var state = State.idle
    @Published private(set) var problem: String?
    private var schedule: Task<Void, Never>?
    private var restartPipe: FileHandle?

    func start() {
        guard schedule == nil else { return }
        schedule = Task {
            while !Task.isCancelled {
                await check()
                do { try await Task.sleep(for: .seconds(24 * 60 * 60)) } catch { return }
            }
        }
    }

    func check() async {
        switch state {
        case .checking, .downloading, .ready, .restarting: return
        default: break
        }
        let previous = state
        state = .checking(hadUpdate: previous.showsUpdate)
        problem = nil
        do {
            var request = URLRequest(url: AppRelease.latest, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let release = try? JSONDecoder().decode(AppRelease.self, from: data),
                  let version = release.version else { throw UpdateError.release }
            let installed = AppVersion.number(Bundle.main.infoDictionary ?? [:]) ?? 0
            state = version > installed ? .available(release, version) : .current
        } catch {
            state = previous
            problem = UpdateError.release.localizedDescription
        }
    }

    func download(_ release: AppRelease, version: Int) async {
        guard case .available(_, let offered) = state, offered == version else { return }
        state = .downloading
        problem = nil
        do {
            let (url, digest) = try release.archive(for: version)
            guard let identifier = Bundle.main.bundleIdentifier else { throw UpdateError.bundle }
            let (archive, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: archive) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.download }
            let update = try await Task.detached {
                try PreparedUpdate.prepare(archive: archive, digest: digest, version: version, identifier: identifier)
            }.value
            state = .ready(update)
        } catch {
            state = .available(release, version)
            problem = (error as? UpdateError ?? .download).localizedDescription
        }
    }

    func restart(with update: PreparedUpdate) {
        do {
            restartPipe = try update.install(at: Bundle.main.bundleURL)
            discard(update)
            state = .restarting
            NSApp.terminate(nil)
        } catch {
            problem = (error as? UpdateError)?.localizedDescription ?? "Couldn’t replace the installed app."
        }
    }

    func cleanUp() {
        if case .ready(let update) = state { discard(update) }
    }

    private func discard(_ update: PreparedUpdate) {
        try? FileManager.default.removeItem(at: update.folder)
    }
}

struct UpdateControls: View {
    @ObservedObject var chat: Chat
    @ObservedObject private var updates = AppUpdates.shared

    private var restartBlock: String? {
        if chat.busy || chat.moving != nil || !chat.queued.isEmpty { return "Wait for the chat to finish." }
        if chat.editingPrompt != nil { return "Finish or cancel editing your prompt first." }
        if !chat.draft.isEmpty || !chat.draftFiles.isEmpty || !chat.draftQuotes.isEmpty { return "Send or clear your draft first." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch updates.state {
            case .idle, .current:
                Button("Check for Updates") { Task { await updates.check() } }
            case .checking:
                Button("Checking for Updates…") {}.disabled(true)
            case .available(let release, let version):
                if Self.canInstall {
                    Button("Update to Version \(version)") { Task { await updates.download(release, version: version) } }
                } else {
                    Link("View Version \(version) on GitHub", destination: AppRelease.releases)
                }
            case .downloading:
                Button("Downloading Update…") {}.disabled(true)
            case .ready(let update):
                Button("Restart to Update") { updates.restart(with: update) }
                    .disabled(restartBlock != nil)
            case .restarting:
                Button("Restarting…") {}.disabled(true)
            }
            if let status {
                Text(status).foregroundStyle(.secondary).lineLimit(2).help(status)
            }
        }
        .font(.system(size: 11))
        .controlSize(.small)
    }

    private var status: String? {
        if let problem = updates.problem { return problem }
        switch updates.state {
        case .current: return "You’re up to date."
        case .available where !Self.canInstall: return "Build the update from source on Intel Macs."
        case .ready: return restartBlock
        default: return nil
        }
    }

    private static var canInstall: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
}
