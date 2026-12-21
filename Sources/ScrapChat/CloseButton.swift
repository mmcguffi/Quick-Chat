import AppKit

/// A close button across the panel's top left corner, like a notification's.
/// It shows while the pointer is over the panel or near the corner.
///
/// It reaches past the panel, so it has a window of its own. The clear parts of that window notice the
/// pointer, but clicks and scrolling go to whatever is under them.
final class CloseButtonWindow: NSPanel {
    /// How far from the corner the pointer is noticed outside the panel.
    private static let reach: CGFloat = 60
    private static let size: CGFloat = 22
    /// From the corner to the button's center, which puts it on the rounded edge.
    private static let inset: CGFloat = 7

    private let button = CloseButton(frame: NSRect(x: reach + inset - size / 2, y: reach - inset - size / 2, width: size, height: size))
    private weak var panel: NSWindow?
    private let hint: () -> String
    private var observers: [NSObjectProtocol] = []
    private var areas: [(NSView, NSTrackingArea)] = []
    private var near = false

    init(on panel: NSWindow, hint: @escaping () -> String, close: @escaping () -> Void) {
        self.panel = panel
        self.hint = hint
        super.init(contentRect: NSRect(x: 0, y: 0, width: 2 * Self.reach, height: 2 * Self.reach),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        appearance = panel.appearance
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = panel.level
        collectionBehavior = panel.collectionBehavior
        let surroundings = NSView()
        surroundings.addSubview(button)
        contentView = surroundings
        button.close = close
        button.alphaValue = 0
        for change in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: change, object: panel, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            })
        }
    }

    // The keyboard stays with the message box.
    override var canBecomeKey: Bool { false }
    // Part of the panel, so VoiceOver and window managers don't find a second window.
    override func accessibilityParent() -> Any? { panel }
    // The panel can be at the edge of the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Call after showing the panel. Hiding the panel hides this too.
    func attach() {
        guard let panel else { return }
        button.toolTip = hint()
        // The pointer may have moved while this was hidden.
        near = false
        button.alphaValue = 0
        follow()
        if parent == nil { panel.addChildWindow(self, ordered: .above) }
    }

    private func follow() {
        guard let panel else { return }
        setFrameOrigin(NSPoint(x: panel.frame.minX - Self.reach, y: panel.frame.maxY - Self.reach))
        let before = near
        look()
        // The panel came to the pointer. Only an area added now is sure to report the pointer leaving.
        if areas.isEmpty || near != before { watch() }
    }

    private func watch() {
        for (view, area) in areas { view.removeTrackingArea(area) }
        areas = [contentView, panel?.contentView].compactMap { $0 }.map { ($0, $0.noticePointer(for: self)) }
    }

    override func mouseEntered(with event: NSEvent) { look() }
    override func mouseExited(with event: NSEvent) { look() }

    private func look() {
        guard let panel else { return }
        let pointer = NSEvent.mouseLocation
        // Unlike contains, this gets the pixels along the top and bottom edges right.
        let now = panel.isVisible && (NSMouseInRect(pointer, panel.frame, false) || NSMouseInRect(pointer, frame, false))
        guard now != near else { return }
        near = now
        NSAnimationContext.runAnimationGroup { context in
            context.duration = now ? 0.12 : 0.2
            button.animator().alphaValue = now ? 1 : 0
        } completionHandler: { [weak self] in
            // The pointer can leave before the areas are in place.
            MainActor.assumeIsolated { self?.look() }
        }
    }
}

private final class CloseButton: NSButton {
    var close: (() -> Void)?
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        imagePosition = .imageOnly
        refusesFirstResponder = true
        setAccessibilityLabel("Hide")
        target = self
        action = #selector(press)
        wantsLayer = true
        noticePointer(for: self)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func press() { close?() }

    // One click is enough while another app has the keyboard.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        // Solid enough to read over any window, as half of it is outside the panel.
        layer?.backgroundColor = NSColor(white: hovered ? 0.42 : 0.29, alpha: 0.97).cgColor
        layer?.cornerRadius = bounds.height / 2
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(white: 1, alpha: 0.24).cgColor
        contentTintColor = NSColor(white: 1, alpha: hovered ? 1 : 0.7)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
}

private extension NSView {
    /// Also while another app is in front.
    @discardableResult func noticePointer(for owner: NSResponder) -> NSTrackingArea {
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: owner)
        addTrackingArea(area)
        return area
    }
}
