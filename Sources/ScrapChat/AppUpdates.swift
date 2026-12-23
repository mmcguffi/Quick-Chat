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
    let version: Int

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
            return Self(folder: folder, app: app, version: version)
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
        case idle, current, available(AppRelease, Int), downloading(Int), ready(PreparedUpdate), restarting
    }

    @Published private(set) var state = State.idle
    @Published private(set) var checking = false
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

    /// Nothing can be started until this is over.
    var busy: Bool {
        switch state {
        case .downloading, .restarting: true
        default: checking
        }
    }

    func check() async {
        // One that is ready only needs a restart.
        if case .ready = state { return }
        guard !busy else { return }
        checking = true
        problem = nil
        // Long enough to see that it did something, even if nothing changed.
        async let pause: Void? = try? Task.sleep(for: .seconds(0.6))
        await findLatest()
        await pause
        checking = false
    }

    private func findLatest() async {
        do {
            var request = URLRequest(url: AppRelease.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let release = try? JSONDecoder().decode(AppRelease.self, from: data),
                  let version = release.version else { throw UpdateError.release }
            let installed = AppVersion.number(Bundle.main.infoDictionary ?? [:]) ?? 0
            state = version > installed ? .available(release, version) : .current
        } catch {
            problem = UpdateError.release.localizedDescription
        }
    }

    /// Downloads the newest version there is now, which can be newer than the one found earlier.
    func downloadLatest() async {
        guard case .available = state, !busy else { return }
        #if arch(arm64)
        await check()
        guard problem == nil, case .available(let release, let version) = state else { return }
        await download(release, version: version)
        #else
        NSWorkspace.shared.open(AppRelease.releases)
        #endif
    }

    private func download(_ release: AppRelease, version: Int) async {
        state = .downloading(version)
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

    func restart(ending chat: Chat) {
        guard case .ready(let update) = state, Self.restartBlock(chat) == nil else { return }
        problem = nil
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

extension AppUpdates {
    /// Restarting ends the open chat, so nothing in it may be unfinished.
    static func restartBlock(_ chat: Chat) -> String? {
        if chat.busy || chat.moving != nil || !chat.queued.isEmpty { return "Wait for the chat to finish, then restart." }
        if chat.editingPrompt != nil { return "Finish or cancel editing your prompt, then restart." }
        if !chat.draft.isEmpty || !chat.draftFiles.isEmpty || !chat.draftQuotes.isEmpty { return "Send or clear your draft, then restart." }
        return nil
    }

    /// Where things stand, or what is in the way.
    func status(for chat: Chat) -> String {
        if checking { return "Checking for updates…" }
        if let problem { return problem }
        switch state {
        case .idle: return "Checks when scrap chat opens and once a day."
        case .current: return "You’re up to date."
        case .available(_, let version):
            #if arch(arm64)
            return "Version \(version) is available."
            #else
            return "Version \(version) is available. Build it from source on Intel Macs."
            #endif
        case .downloading(let version): return "Downloading version \(version)…"
        case .ready(let update): return Self.restartBlock(chat) ?? "Version \(update.version) is ready. Restart to use it."
        case .restarting: return "Restarting…"
        }
    }
}

/// The next step towards the newest version, for Settings.
struct UpdateButton: View {
    @ObservedObject var chat: Chat
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        switch updates.state {
        case .idle, .current:
            Button("Check for Updates") { Task { await updates.check() } }.disabled(updates.busy)
        case .available, .downloading:
            Button("Update") { Task { await updates.downloadLatest() } }.disabled(updates.busy)
        case .ready, .restarting:
            Button("Restart to Update") { updates.restart(ending: chat) }
                .disabled(updates.busy || AppUpdates.restartBlock(chat) != nil)
        }
    }
}

/// The same steps as a single icon at the top of the sidebar.
struct SidebarUpdateButton: View {
    @ObservedObject var chat: Chat
    /// Tells the sidebar to say how it went.
    let used: () -> Void
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        if case .ready = updates.state {
            Button("Restart") {
                used()
                updates.restart(ending: chat)
            }
            .buttonStyle(RestartPill())
            .help(updates.status(for: chat))
        } else if updates.busy {
            // The angle comes from the clock, as a repeating animation can keep going after it should stop.
            TimelineView(.animation) { time in
                HeaderIcon(symbol: "arrow.clockwise")
                    .rotationEffect(.degrees(time.date.timeIntervalSinceReferenceDate.remainder(dividingBy: 0.8) * 450))
            }
            .accessibilityLabel(updates.status(for: chat))
            .help(updates.status(for: chat))
        } else if case .available = updates.state {
            HeaderButton(symbol: "arrow.down.circle", label: "Update", hint: "Download the newest version") {
                used()
                Task { await updates.downloadLatest() }
            }
        } else {
            HeaderButton(symbol: "arrow.clockwise", label: "Check for Updates", hint: "Check for updates") {
                used()
                Task { await updates.check() }
            }
        }
    }
}

private struct RestartPill: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.black)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(Color.white.opacity(hovered || configuration.isPressed ? 1 : 0.88), in: Capsule())
            .frame(height: 26)
            .padding(.trailing, 4)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}
