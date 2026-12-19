import AppKit
import WebKit

/// Shows T3's own Providers page, where providers, sign-ins and custom models are managed.
@MainActor
final class ModelSettings: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow?
    private var server: T3Server?
    private var stopping: T3Server?
    private var opening: Task<Void, Never>?
    private var location: NSKeyValueObservation?
    private var before: NSDictionary?
    /// Says whether the providers changed while the window was open.
    var onClose: ((Bool) -> Void)?

    /// Leaves only the Providers page, filling the window. If T3 changes its layout, the whole page shows.
    private static let trim = """
        const trim = () => {
          const page = document.querySelector('[data-settings-page-scroll]');
          let nav = document.querySelector('[data-settings-section]');
          if (!page || !nav) return;
          while (nav.parentElement && !nav.parentElement.contains(page)) nav = nav.parentElement;
          nav.style.display = 'none';
          const dialog = page.closest('[role=dialog]');
          if (dialog) Object.assign(dialog.style, { position: 'fixed', inset: '0', width: '100vw', height: '100vh',
            maxWidth: 'none', maxHeight: 'none', margin: '0', borderRadius: '0', border: '0' });
        };
        new MutationObserver(trim).observe(document.documentElement, { childList: true, subtree: true });
        """

    func open() {
        if window == nil { create() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func create() {
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 720),
                                    styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                    backing: .buffered, defer: false)
        window.title = "Models and Accounts"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 560, height: 400)
        window.delegate = self
        window.center()
        self.window = window
        show("Opening T3’s model settings…")
        opening = Task {
            do {
                let page = try await load()
                guard !Task.isCancelled else { return }
                window.contentView = page
            } catch {
                if !Task.isCancelled { show(error.localizedDescription) }
            }
        }
    }

    private func load() async throws -> NSView {
        try T3CLI.checkInstalled()
        // Only one server can use the folder, so let an earlier one finish.
        await stopping?.finishStopping()
        try Task.checkCancellation()
        let home = try ModelCatalog.createHome()
        let server = T3Server(home: home, cli: T3CLI(folder: home, temporary: home))
        self.server = server
        try await server.start()
        // There is no settings file until something is first changed.
        before = ModelCatalog.providers() ?? [:]

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.trim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for cookie in try await server.cookies() {
            await configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        }
        let page = WKWebView(frame: .zero, configuration: configuration)
        page.navigationDelegate = self
        page.uiDelegate = self
        // The page's own close button leaves settings.
        location = page.observe(\.url) { [weak self] page, _ in
            MainActor.assumeIsolated {
                guard let path = page.url?.path, !path.hasPrefix("/settings") else { return }
                self?.window?.performClose(nil)
            }
        }
        page.load(URLRequest(url: server.address.appending(path: "settings/providers")))
        return page
    }

    private func show(_ message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.isSelectable = true
        label.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
        window?.contentView = view
    }

    func windowWillClose(_ notification: Notification) {
        opening?.cancel()
        location = nil
        window = nil
        server?.stop()
        stopping = server
        server = nil
        let changed = before != nil && before != ModelCatalog.providers() ?? [:]
        before = nil
        onClose?(changed)
    }

    func shutDown() async {
        window?.close()
        await stopping?.finishStopping()
    }

    // MARK: Links

    /// Sign-in pages and other links belong in the user's browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, action.targetFrame?.isMainFrame != false,
              ["http", "https", "mailto"].contains(url.scheme), url.port != server?.address.port else { return .allow }
        NSWorkspace.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Quick Chat has no File menu to provide ⌘W.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
