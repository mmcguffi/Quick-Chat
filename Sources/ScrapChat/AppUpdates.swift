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

        /// There is something newer, so the sidebar offers it instead of a check.
        var offersUpdate: Bool {
            switch self {
            case .idle, .current: false
            case .available, .downloading, .ready, .restarting: true
            }
        }

        /// What a finished check changes. It can replace an update that was found or downloaded earlier.
        func afterFinding(_ release: AppRelease, version: Int, installed: Int) -> State {
            switch self {
            case .downloading, .restarting: self
            case .ready(let update) where version == update.version: self
            default: version > installed ? .available(release, version) : .current
            }
        }
    }

    @Published private(set) var state = State.idle
    @Published private(set) var checking = false
    @Published private(set) var problem: String?
    /// Downloaded earlier, and still there if the newer one that was found since can't be downloaded.
    private var fallback: PreparedUpdate?
    private var schedule: Task<Void, Never>?
    private var restartPipe: FileHandle?

    func start() {
        guard schedule == nil else { return }
        schedule = Task {
            while !Task.isCancelled {
                // One that is ready to install stays, unless the user looks for a newer one.
                if case .ready = state {} else { await check() }
                do { try await Task.sleep(for: .seconds(24 * 60 * 60)) } catch { return }
            }
        }
    }

    var canCheck: Bool {
        switch state {
        case .downloading, .restarting: false
        default: !checking
        }
    }

    func check() async {
        guard canCheck else { return }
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
            let next = state.afterFinding(release, version: version, installed: installed)
            if case .ready(let update) = state {
                if version > update.version { fallback = update }
                // Its release was withdrawn.
                if version < update.version { discard(update) }
            } else if let update = fallback, version <= update.version {
                fallback = nil
                discard(update)
            }
            state = next
        } catch {
            // A download may have started meanwhile, and has its own problems to report.
            if case .downloading = state { return }
            problem = UpdateError.release.localizedDescription
        }
    }

    func download(_ release: AppRelease, version: Int) async {
        guard case .available(_, let offered) = state, offered == version else { return }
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
            if let fallback { discard(fallback) }
            fallback = nil
            state = .ready(update)
        } catch {
            state = fallback.map { .ready($0) } ?? .available(release, version)
            fallback = nil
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
        if let fallback { discard(fallback) }
    }

    private func discard(_ update: PreparedUpdate) {
        try? FileManager.default.removeItem(at: update.folder)
    }
}

// MARK: Views

extension AppUpdates {
    /// What stands in the way: something that went wrong, or that has to happen before restarting.
    func obstacle(for chat: Chat) -> String? {
        if checking { return nil }
        var block: String?
        if case .ready = state { block = Self.restartBlock(chat) }
        if problem != nil || block != nil { return [problem, block].compactMap { $0 }.joined(separator: " ") }
        #if !arch(arm64)
        if case .available = state { return "Build the update from source on Intel Macs." }
        #endif
        return nil
    }

    /// Everything to say beside the version. A failed check says nothing about being up to date.
    func detail(for chat: Chat) -> String {
        guard let obstacle = obstacle(for: chat) else { return status }
        return state.offersUpdate ? "\(status) \(obstacle)" : obstacle
    }

    /// Restarting ends the open chat, so nothing in it may be unfinished.
    static func restartBlock(_ chat: Chat) -> String? {
        if chat.busy || chat.moving != nil || !chat.queued.isEmpty { return "Wait for the chat to finish, then restart." }
        if chat.editingPrompt != nil { return "Finish or cancel editing your prompt, then restart." }
        if !chat.draft.isEmpty || !chat.draftFiles.isEmpty || !chat.draftQuotes.isEmpty { return "Send or clear your draft, then restart." }
        return nil
    }

    /// The next step towards a newer version, if there is one to take now.
    func nextStep(for chat: Chat) -> (() -> Void)? {
        // The check may be about to find a newer one.
        if checking { return nil }
        switch state {
        case .available(let release, let version):
            #if arch(arm64)
            return { Task { await self.download(release, version: version) } }
            #else
            return { NSWorkspace.shared.open(AppRelease.releases) }
            #endif
        case .ready(let update):
            return Self.restartBlock(chat) == nil ? { self.restart(with: update) } : nil
        default: return nil
        }
    }

    /// What the button for the next step says, short enough for the sidebar.
    var offer: String? {
        switch state {
        case .idle, .current: return nil
        case .available(_, let version):
            #if arch(arm64)
            return "Update to Version \(version)"
            #else
            return "Version \(version) on GitHub"
            #endif
        case .downloading: return "Downloading…"
        case .ready: return "Restart to Update"
        case .restarting: return "Restarting…"
        }
    }

    var status: String {
        if checking { return "Checking for updates…" }
        switch state {
        case .idle: return "Checks when scrap chat opens and once a day."
        case .current: return "You’re up to date."
        case .available(_, let version): return "Version \(version) is available."
        case .downloading(let version): return "Downloading version \(version)…"
        case .ready(let update): return "Version \(update.version) is ready."
        case .restarting: return "Restarting…"
        }
    }
}

/// Turns while there is something to wait for.
struct SpinningArrow: View {
    let spinning: Bool

    var body: some View {
        // A repeating animation can keep going after it should stop, so the angle comes from the clock.
        TimelineView(.animation(paused: !spinning)) { time in
            Image(systemName: "arrow.clockwise")
                .rotationEffect(.degrees(spinning ? time.date.timeIntervalSinceReferenceDate.remainder(dividingBy: 0.8) * 450 : 0))
        }
    }
}

/// Looks for a newer version, even if one was already found.
private struct CheckAgainButton: View {
    @ObservedObject private var updates = AppUpdates.shared
    @State private var hovered = false

    var body: some View {
        Button { Task { await updates.check() } } label: {
            SpinningArrow(spinning: updates.checking || !updates.canCheck)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(hovered && updates.canCheck ? 0.9 : 0.5))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!updates.canCheck)
        .onHover { hovered = $0 }
        .accessibilityLabel("Check for Updates")
        .help("Check for an even newer version")
    }
}

/// The line under the sidebar's top row that offers the update, or says how a check went.
struct SidebarUpdate: View {
    @ObservedObject var chat: Chat
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        let step = updates.nextStep(for: chat)
        VStack(alignment: .leading, spacing: 0) {
            if let offer = updates.offer {
                HStack(spacing: 0) {
                    Button { step?() } label: {
                        Text(offer)
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(step == nil)
                    CheckAgainButton()
                }
            }
            if let note = updates.state.offersUpdate ? updates.obstacle(for: chat) : updates.detail(for: chat) {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 10)
                    .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one control beside the version in Settings. Checking again is the small arrow next to the version.
struct UpdateButton: View {
    @ObservedObject var chat: Chat
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        if let offer = updates.offer {
            let step = updates.nextStep(for: chat)
            Button(offer) { step?() }.disabled(step == nil)
        } else {
            Button("Check for Updates") { Task { await updates.check() } }.disabled(!updates.canCheck)
        }
    }
}
