import AppKit

/// Brings chats and settings over from when this app was called Quick Chat.
@MainActor
enum EarlierName {
    private static let id = "io.github.mmcguffi.quick-chat"

    /// Runs before anything reads the settings or chats.
    static func moveIn() {
        guard let current = Bundle.main.bundleIdentifier, current != id, quitEarlierApp() else { return }
        moveFiles(from: .applicationSupportDirectory.appending(path: "Quick Chat"),
                  to: .applicationSupportDirectory.appending(path: "scrap chat"))
        copySettings(from: id, to: current)
    }

    /// It would keep using its files, and the same shortcut. False if it is still running.
    private static func quitEarlierApp() -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
        // Quits the way `kill` does, which it answers by deleting its open chat first.
        for app in running { kill(app.processIdentifier, SIGTERM) }
        for _ in 0..<150 where running.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(100_000) }
        return !running.contains { kill($0.processIdentifier, 0) == 0 }
    }

    /// Anything else in the folder stays, such as Moved Chats: the apps those chats went to look for them there.
    static func moveFiles(from old: URL, to new: URL) {
        let files = FileManager.default
        for name in ["chats.json", "Open Chats", "T3"] {
            let item = old.appending(path: name), place = new.appending(path: name)
            // An empty folder there is nothing to keep. This leaves anything else alone.
            rmdir(place.path)
            guard files.fileExists(atPath: item.path), !files.fileExists(atPath: place.path) else { continue }
            do {
                try files.createDirectory(at: new, withIntermediateDirectories: true)
                try files.moveItem(at: item, to: place)
            } catch {
                NSLog("scrap chat couldn’t move %@ from Quick Chat: %@", name, error.localizedDescription)
            }
        }
        // Only succeeds if nothing is left in it.
        rmdir(old.path)
    }

    static func copySettings(from old: String, to new: String) {
        let defaults = UserDefaults.standard
        guard defaults.persistentDomain(forName: new)?.isEmpty != false,
              let saved = defaults.persistentDomain(forName: old) else { return }
        defaults.setPersistentDomain(saved, forName: new)
    }
}
