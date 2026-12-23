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

/// How much of an update is here, from 0 to 1. It changes often, so it is apart from the rest and only redraws what shows it.
@MainActor
final class DownloadProgress: ObservableObject {
    @Published fileprivate(set) var fraction = 0.0
}

@MainActor
final class AppUpdates: ObservableObject {
    static let shared = AppUpdates()

    enum State {
        case idle, current, available(AppRelease, Int), downloading, ready(PreparedUpdate), restarting
    }

    @Published private(set) var state = State.idle
    @Published private(set) var checking = false
    let progress = DownloadProgress()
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
        // One that is ready only needs a restart.
        case .downloading, .ready, .restarting: return
        default: if checking { return }
        }
        checking = true
        problem = nil
        // Long enough to see that it did something, even if nothing changed.
        async let pause: Void? = try? Task.sleep(for: .seconds(0.6))
        let found = try? await Self.latest()
        // A download that started meanwhile has looked for itself.
        switch state {
        case .idle, .current, .available:
            if let (release, version) = found {
                state = version > Self.installed ? .available(release, version) : .current
            } else if case .available = state {
                // The one found earlier still stands.
            } else {
                problem = UpdateError.release.localizedDescription
            }
        default: break
        }
        await pause
        checking = false
    }

    private static var installed: Int { AppVersion.number(Bundle.main.infoDictionary ?? [:]) ?? 0 }

    private static func latest() async throws -> (AppRelease, Int) {
        var request = URLRequest(url: AppRelease.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(AppRelease.self, from: data),
              let version = release.version else { throw UpdateError.release }
        return (release, version)
    }

    /// Downloads the newest version there is now, which can be newer than the one found earlier.
    func download() async {
        guard case .available(var release, var version) = state else { return }
        #if arch(arm64)
        state = .downloading
        progress.fraction = 0
        problem = nil
        do {
            // Nothing says so, as it only matters that the right one arrives. The one found earlier will do
            // if there is no answer, or if the newest has nothing to download.
            if let newest = try? await Self.latest(),
               newest.1 <= Self.installed || (try? newest.0.archive(for: newest.1)) != nil { (release, version) = newest }
            guard version > Self.installed else { return state = .current }
            let (url, digest) = try release.archive(for: version)
            guard let identifier = Bundle.main.bundleIdentifier else { throw UpdateError.bundle }
            let archive = try await fetch(url)
            defer { try? FileManager.default.removeItem(at: archive) }
            let update = try await Task.detached { [version] in
                try PreparedUpdate.prepare(archive: archive, digest: digest, version: version, identifier: identifier)
            }.value
            state = .ready(update)
        } catch {
            state = .available(release, version)
            problem = (error as? UpdateError ?? .download).localizedDescription
        }
        #else
        NSWorkspace.shared.open(AppRelease.releases)
        #endif
    }

    /// Downloads to a file, keeping `progress` up to date. The async version of this doesn't report any.
    private func fetch(_ url: URL) async throws -> URL {
        let place = FileManager.default.temporaryDirectory.appending(path: "scrap-chat-download-\(UUID().uuidString).zip")
        var watching: Task<Void, Never>?
        defer { watching?.cancel() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let task = URLSession.shared.downloadTask(with: url) { file, response, error in
                done.resume(with: Result {
                    guard let file, (response as? HTTPURLResponse)?.statusCode == 200 else { throw error ?? UpdateError.download }
                    // It is deleted as soon as this returns.
                    try FileManager.default.moveItem(at: file, to: place)
                })
            }
            watching = Task {
                while !Task.isCancelled {
                    let fraction = task.progress.fractionCompleted
                    if fraction > progress.fraction { progress.fraction = fraction }
                    try? await Task.sleep(for: .seconds(0.05))
                }
            }
            task.resume()
        }
        progress.fraction = 1
        return place
    }

    func restart(ending chat: Chat) {
        guard case .ready(let update) = state else { return }
        problem = nil
        guard Self.restartBlock(chat) == nil else { return }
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

    /// A known update couldn't be downloaded or installed.
    var failed: Bool {
        switch state {
        case .available, .ready: problem != nil
        default: false
        }
    }

    /// Where things stand, or what is in the way.
    func status(for chat: Chat) -> String {
        if case .ready = state, let block = Self.restartBlock(chat) { return block }
        if let problem { return problem }
        switch state {
        // Looking again for one that is newer than the known one stays quiet.
        case .idle where checking, .current where checking: return "Checking for updates…"
        case .idle: return "Checks when scrap chat opens and once a day."
        case .current: return "You’re up to date."
        case .available(_, let version):
            #if arch(arm64)
            return "Version \(version) is available."
            #else
            return "Version \(version) is available. Build it from source on Intel Macs."
            #endif
        case .downloading: return "Downloading the update…"
        case .ready(let update): return "Version \(update.version) is ready. Restart to use it."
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
            Button("Check for Updates") { Task { await updates.check() } }.disabled(updates.checking)
        case .available:
            #if arch(arm64)
            Button("Update") { Task { await updates.download() } }
            #else
            Button("View on GitHub") { Task { await updates.download() } }
            #endif
        case .downloading:
            DownloadBar(progress: updates.progress)
        case .ready:
            Button("Restart to Update") { updates.restart(ending: chat) }.disabled(AppUpdates.restartBlock(chat) != nil)
        case .restarting:
            Button("Restart to Update") {}.disabled(true)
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
        switch updates.state {
        case .idle, .current:
            if updates.checking {
                // The angle comes from the clock, as a repeating animation can keep going after it should stop.
                TimelineView(.animation) { time in
                    HeaderIcon(symbol: "arrow.clockwise")
                        .rotationEffect(.degrees(time.date.timeIntervalSinceReferenceDate.remainder(dividingBy: 0.8) * 450))
                }
                .accessibilityLabel("Checking for Updates")
                .help("Checking for updates…")
            } else {
                HeaderButton(symbol: "arrow.clockwise", label: "Check for Updates", hint: "Check for updates") {
                    used()
                    Task { await updates.check() }
                }
            }
        case .available:
            #if arch(arm64)
            HeaderButton(symbol: "arrow.down.circle", label: "Update", hint: "Download the update", action: download)
            #else
            HeaderButton(symbol: "arrow.up.right.circle", label: "View Update on GitHub", hint: "View the update on GitHub", action: download)
            #endif
        case .downloading:
            DownloadRing(progress: updates.progress)
                .help("Downloading the update…")
        case .ready, .restarting:
            Button("Restart") {
                used()
                updates.restart(ending: chat)
            }
            .buttonStyle(RestartPill())
            .help("Restart to use the new version")
        }
    }

    private func download() {
        used()
        Task { await updates.download() }
    }
}

private struct DownloadBar: View {
    @ObservedObject var progress: DownloadProgress

    var body: some View {
        ProgressView(value: progress.fraction)
            .frame(width: 120)
            .animation(.linear(duration: 0.15), value: progress.fraction)
            .accessibilityLabel("Downloading")
    }
}

/// The download icon, with its circle filling up.
private struct DownloadRing: View {
    @ObservedObject var progress: DownloadProgress

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.22), lineWidth: 2)
            Circle()
                // A start is visible right away.
                .trim(from: 0, to: max(0.06, progress.fraction))
                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.15), value: progress.fraction)
            Image(systemName: "arrow.down").font(.system(size: 7, weight: .bold))
        }
        .frame(width: 14, height: 14)
        .frame(width: 30, height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Downloading")
        .accessibilityValue(progress.fraction.formatted(.percent.precision(.fractionLength(0))))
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
