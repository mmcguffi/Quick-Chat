import SwiftUI

/// A message as one piece of text, so highlighting can run across its paragraphs, lists and code.
struct MessageText: NSViewRepresentable {
    let content: RichText
    /// Takes only the width it needs, for a message bubble.
    var hugs = false

    func makeNSView(context: Context) -> MessageTextView { MessageTextView.make() }

    func updateNSView(_ view: MessageTextView, context: Context) { view.show(content) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MessageTextView, context: Context) -> CGSize? {
        nsView.show(content)
        // SwiftUI also asks about no width and endless width, which would only disturb the layout.
        let width = proposal.width.map { $0 > 20 && $0 < 10_000 ? $0 : nsView.frame.width } ?? nsView.frame.width
        return nsView.size(for: width, hugs: hugs)
    }
}

final class MessageTextView: NSTextView {
    private var content = RichText.empty
    private var copyButtons: [CodeCopyButton] = []
    private var blocks: BlockLayout? { layoutManager as? BlockLayout }

    static func make() -> MessageTextView {
        let storage = NSTextStorage()
        let layout = BlockLayout()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = MessageTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10), textContainer: container)
        view.textContainerInset = .zero
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        // Without a text color, so highlighted code keeps its own.
        view.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        view.linkTextAttributes = [.foregroundColor: NSColor(red: 0.45, green: 0.68, blue: 1, alpha: 1), .cursor: NSCursor.pointingHand]
        let blank = DragView(frame: view.bounds)
        blank.autoresizingMask = [.width, .height]
        view.addSubview(blank)
        return view
    }

    /// Changes only what is new, so a growing reply keeps its highlighted text.
    func show(_ new: RichText) {
        guard new !== content, let textStorage else { return }
        let same = zip(content.pieces, new.pieces).prefix { $0 === $1 || $0.isEqual(to: $1) }.count
        let start = new.pieces.prefix(same).reduce(0) { $0 + $1.length }
        let rest = NSMutableAttributedString()
        for piece in new.pieces.dropFirst(same) { rest.append(piece) }
        content = new
        blocks?.decorations = new.extras.decorations
        textStorage.replaceCharacters(in: NSRange(location: start, length: textStorage.length - start), with: rest)
        needsDisplay = true
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    func size(for width: CGFloat, hugs: Bool) -> CGSize {
        guard let textContainer, let blocks else { return .zero }
        if textContainer.size.width != width { textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        blocks.ensureLayout(for: textContainer)
        let height = ceil(blocks.usedRect(for: textContainer).maxY)
        guard hugs, !content.extras.fills else { return CGSize(width: width, height: height) }
        let used = blocks.usedWidth(of: NSRange(location: 0, length: textStorage?.length ?? 0))
        return CGSize(width: min(ceil(used) + 1 + content.extras.trailing, width), height: height)
    }

    override func layout() {
        super.layout()
        while copyButtons.count < content.extras.code.count {
            let button = CodeCopyButton()
            addSubview(button)
            copyButtons.append(button)
        }
        while copyButtons.count > content.extras.code.count { copyButtons.removeLast().removeFromSuperview() }
        for (button, code) in zip(copyButtons, content.extras.code) {
            button.code = code.text
            guard let area = blocks?.area(of: code.range) else { continue }
            button.frame = NSRect(x: bounds.width - 30, y: area.minY + 3, width: 24, height: 22)
        }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    // MARK: Highlighting

    /// Dragging here highlights text instead of moving the panel.
    override var mouseDownCanMoveWindow: Bool { false }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    /// Where there is something to highlight, leaving out the room after lines and between paragraphs.
    private func lines(in area: NSRect) -> [NSRect] {
        guard let blocks, let textContainer else { return [] }
        var lines: [NSRect] = []
        blocks.enumerateLineFragments(forGlyphRange: blocks.glyphRange(forBoundingRect: area, in: textContainer)) { _, used, _, _, _ in
            // Highlighting can start slightly beside the text. Lines that only hold space have almost no width.
            if used.width > 1 { lines.append(used.insetBy(dx: -4, dy: 0)) }
        }
        return lines
    }

    private func hasText(at point: NSPoint) -> Bool {
        lines(in: NSRect(x: point.x - 4, y: point.y, width: 8, height: 1)).contains { $0.contains(point) }
    }

    /// Only clicks beside the text reach the view that moves the panel.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit is DragView && hasText(at: convert(point, from: superview)) ? self : hit
    }

    private func cursor(for event: NSEvent) -> NSCursor {
        let place = convert(event.locationInWindow, from: nil)
        guard hasText(at: place), !copyButtons.contains(where: { $0.frame.contains(place) }),
              let blocks, let textContainer, let textStorage else { return .arrow }
        let glyph = blocks.glyphIndex(for: place, in: textContainer)
        guard blocks.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(place) else { return .iBeam }
        let character = blocks.characterIndexForGlyph(at: glyph)
        return textStorage.attribute(.link, at: character, effectiveRange: nil) == nil ? .iBeam : .pointingHand
    }

    // The text view would show the I-beam everywhere in its frame.
    override func resetCursorRects() {
        let shown = visibleRect.intersection(bounds)
        for line in lines(in: shown) { addCursorRect(line.intersection(shown), cursor: .iBeam) }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        showCursor(for: event)
    }

    override func cursorUpdate(with event: NSEvent) { showCursor(for: event) }

    private func showCursor(for event: NSEvent) {
        // What covers the text, such as the Quote button, has its own.
        guard let content = window?.contentView, let frame = content.superview,
              content.hitTest(frame.convert(event.locationInWindow, from: nil))?.isDescendant(of: self) == true else { return }
        cursor(for: event).set()
    }

    /// The highlighted text as it should read elsewhere, with bullets as dashes.
    var highlighted: String {
        guard let textStorage else { return "" }
        let range = selectedRange()
        let text = NSMutableString()
        textStorage.enumerateAttribute(.copied, in: range, options: []) { value, part, _ in
            guard let copied = value as? String else { return text.append((string as NSString).substring(with: part)) }
            var whole = NSRange()
            textStorage.attribute(.copied, at: part.location, longestEffectiveRange: &whole,
                                  in: NSRange(location: 0, length: textStorage.length))
            // Half of a bullet isn't worth copying.
            if whole == part { text.append(copied) }
        }
        return (text as String).trimmingCharacters(in: .newlines)
    }

    /// Colors and fonts stay behind, as white text is no use in most documents.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        type == .string && pasteboard.setString(highlighted, forType: .string)
    }

    // MARK: Accessibility

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
}

private final class CodeCopyButton: NSButton {
    var code = ""
    private var reset: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .white.withAlphaComponent(0.74)
        refusesFirstResponder = true
        target = self
        action = #selector(copyCode)
        update(copied: false)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private func update(copied: Bool) {
        image = NSImage(systemSymbolName: copied ? "checkmark" : "square.on.square", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        toolTip = copied ? "Copied" : "Copy code"
        setAccessibilityLabel(copied ? "Copied" : "Copy code")
    }

    @objc private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        update(copied: true)
        reset?.cancel()
        reset = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1.5))
                self?.update(copied: false)
            } catch {}
        }
    }
}
