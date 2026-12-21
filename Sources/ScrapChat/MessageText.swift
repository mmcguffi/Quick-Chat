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

    override func mouseMoved(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        if copyButtons.contains(where: { $0.frame.contains(place) }) { NSCursor.arrow.set() } else { super.mouseMoved(with: event) }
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
