import SwiftUI

/// The message box. It shows Markdown as it is typed, but its text stays exactly what was typed.
struct Composer: NSViewRepresentable {
    /// Lets the panel put the cursor in the message box.
    @MainActor final class Handle {
        fileprivate(set) weak var view: ComposerView?

        func focus() {
            guard let view else { return }
            view.window?.makeFirstResponder(view)
            view.scrollRangeToVisible(view.selectedRange())
        }
    }

    @Binding var text: String
    let handle: Handle
    let onFocus: () -> Void
    let onSend: () -> Void
    let onTab: () -> Void
    /// Offers files or a picture that was pasted or dropped. False leaves it to the text.
    let onAttach: (NSPasteboard) -> Bool
    @Environment(\.isEnabled) private var isEnabled

    static let lineHeight: CGFloat = 22
    private static let maxHeight: CGFloat = 155

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = ComposerView.make()
        view.delegate = context.coordinator
        handle.view = view
        // The same size, as the text view keeps any difference in width from here on.
        let scroll = NSScrollView(frame: view.frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? ComposerView else { return }
        view.onFocus = onFocus
        view.onSend = onSend
        view.onAttach = onAttach
        view.isEditable = isEnabled
        view.isSelectable = isEnabled
        if view.string != text { view.replaceAll(with: text) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let view = nsView.documentView as? ComposerView else { return nil }
        // SwiftUI also asks about no width and endless width, which would only disturb the layout.
        let width = proposal.width.map { $0 > 40 && $0 < 10_000 ? $0 : nsView.frame.width } ?? nsView.frame.width
        return CGSize(width: width, height: min(max(view.height(for: width), Self.lineHeight), Self.maxHeight))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Composer

        init(_ parent: Composer) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? ComposerView else { return }
            view.restyle()
            parent.text = view.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? ComposerView)?.selectionMoved()
        }

        func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                      toCharacterRange new: NSRange) -> NSRange {
            (view as? ComposerView)?.skipHidden(from: old, to: new) ?? new
        }

        /// Code isn't prose, so it isn't marked.
        func textView(_ view: NSTextView, didCheckTextIn range: NSRange, types: NSTextCheckingTypes,
                      options: [NSSpellChecker.OptionKey: Any], results: [NSTextCheckingResult],
                      orthography: NSOrthography, wordCount: Int) -> [NSTextCheckingResult] {
            guard let code = (view as? ComposerView)?.code else { return results }
            return results.filter { result in
                result.resultType == .orthography || !code.contains { NSIntersectionRange($0, result.range).length > 0 }
            }
        }

        func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
            guard let view = view as? ComposerView else { return false }
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                if view.isInCode { view.addLine() } else { view.onSend?() }
            case #selector(NSResponder.insertTab(_:)):
                if view.isInCode { view.insertText("    ", replacementRange: view.selectedRange()) } else { parent.onTab() }
            case #selector(NSResponder.deleteBackward(_:)):
                return view.deleteQuoteMarker()
            default: return false
            }
            return true
        }
    }
}

final class ComposerView: NSTextView {
    fileprivate var onFocus: (() -> Void)?
    fileprivate var onSend: (() -> Void)?
    fileprivate var onAttach: ((NSPasteboard) -> Bool)?
    private var markup = Markup()
    private var revealed: [Int] = []

    fileprivate static func make() -> ComposerView {
        let storage = NSTextStorage()
        let layout = BlockLayout()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = ComposerView(frame: NSRect(x: 0, y: 0, width: 400, height: Composer.lineHeight), textContainer: container)
        view.textContainerInset = NSSize(width: 0, height: 1.5)
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.insertionPointColor = .white
        // Curly quotes and long dashes would break pasted or typed code.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        // Like a browser text box: misspelled words are underlined, and nothing is changed while you type.
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isGrammarCheckingEnabled = false
        view.inlinePredictionType = .no
        view.isContinuousSpellCheckingEnabled = true
        view.enabledTextCheckingTypes = NSTextCheckingResult.CheckingType.spelling.rawValue
        view.setAccessibilityLabel("Message")
        view.restyle()
        return view
    }

    /// Dragging here selects text instead of moving the panel.
    override var mouseDownCanMoveWindow: Bool { false }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocus?()
        return true
    }

    // MARK: Files

    override func paste(_ sender: Any?) {
        if Chat.canAttach(from: .general), onAttach?(.general) == true { return }
        super.paste(sender)
    }

    /// Plain text boxes turn off Paste when only a picture was copied.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, Chat.canAttach(from: .general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    /// The panel takes files wherever they are dropped. The text would only add their paths.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Chat.canAttach(from: sender.draggingPasteboard) ? (isEditable ? .copy : []) : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Chat.canAttach(from: sender.draggingPasteboard) ? (isEditable ? .copy : []) : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        Chat.canAttach(from: sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if Chat.canAttach(from: sender.draggingPasteboard) { return onAttach?(sender.draggingPasteboard) == true }
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if let sender, Chat.canAttach(from: sender.draggingPasteboard) { return }
        super.concludeDragOperation(sender)
    }

    fileprivate func height(for width: CGFloat) -> CGFloat {
        guard let textContainer, let layoutManager else { return 0 }
        // The text container follows the view's width.
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height + textContainerInset.height * 2)
    }

    /// For text that wasn't typed here, such as a quote or an emptied message.
    fileprivate func replaceAll(with text: String) {
        undoManager?.removeAllActions()
        string = text
        restyle()
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    // MARK: Editing

    private var text: NSString { string as NSString }

    private var currentLine: Markup.Line? {
        let place = selectedRange().location
        return markup.lines.last { $0.range.location <= place }
    }

    fileprivate var isInCode: Bool {
        switch currentLine?.kind {
        case .code, .opening: true
        default: false
        }
    }

    /// Where the message has code, in blocks and within lines.
    fileprivate var code: [NSRange] {
        markup.codeBlocks.map(\.range) + markup.spans.filter { $0.kind == .code }.map(\.range)
    }

    /// Starts a new line that carries on a quote, list or indented code. On an empty one, it ends it instead.
    func addLine() {
        let selected = selectedRange()
        // Makes this a step of its own to undo.
        breakUndoCoalescing()
        guard let line = currentLine else { return insertText("\n", replacementRange: selected) }
        let typed = text.substring(with: line.range)
        var start = ""
        switch line.kind {
        case .quote, .item:
            let marker = (typed as NSString).substring(to: line.marker)
            guard selected.location >= line.range.location + line.marker else { break }
            if typed.dropFirst(marker.count).allSatisfy(\.isWhitespace), selected.length == 0 {
                return insertText("", replacementRange: line.range)
            }
            start = line.kind == .quote ? "> " : Markup.next(after: marker)
        case .code:
            start = String(typed.prefix { $0 == " " || $0 == "\t" })
        default: break
        }
        insertText("\n" + start, replacementRange: selected)
    }

    /// The marker is drawn as a bar, so one press of Delete removes all of it.
    fileprivate func deleteQuoteMarker() -> Bool {
        let place = selectedRange()
        guard place.length == 0, let line = currentLine, line.kind == .quote,
              place.location == line.range.location + line.marker else { return false }
        breakUndoCoalescing()
        insertText("", replacementRange: NSRange(location: line.range.location, length: line.marker))
        return true
    }

    /// Keeps the cursor out of a quote's hidden marker.
    fileprivate func skipHidden(from old: NSRange, to new: NSRange) -> NSRange {
        guard new.length == 0, !hasMarkedText(),
              let line = markup.lines.last(where: { $0.range.location <= new.location }), line.kind == .quote,
              NSMaxRange(line.range) <= text.length, new.location < line.range.location + line.marker else { return new }
        let after = line.range.location + line.marker
        // Moving left from the start of the quote leads to the line above.
        let place = old.length == 0 && old.location == after && line.range.location > 0 ? line.range.location - 1 : after
        return NSRange(location: place, length: 0)
    }

    // MARK: Styling

    private static let font = NSFont.systemFont(ofSize: 16)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let labelFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let dim = NSColor.white.withAlphaComponent(0.55)
    private static let plain: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.white, .paragraphStyle: NSParagraphStyle.default,
    ]

    private static func paragraph(indent: CGFloat, hanging: CGFloat = 0, tail: CGFloat = 0, height: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        style.headIndent = indent + hanging
        style.tailIndent = -tail
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return style
    }

    private static let quoted = paragraph(indent: 12)
    private static let opening = paragraph(indent: 12, tail: 12, height: 27)
    private static let coded = paragraph(indent: 12, tail: 12)
    private static let closing = paragraph(indent: 12, tail: 12, height: 15)

    fileprivate func restyle() {
        // Text that is still being composed, such as Japanese, has styling of its own.
        guard !hasMarkedText() else { return }
        markup = Markup(of: string)
        revealed = markup.touched(by: selectedRange())
        applyStyles()
    }

    fileprivate func selectionMoved() {
        guard !hasMarkedText(), markup.length == text.length else { return }
        let touched = markup.touched(by: selectedRange())
        if touched != revealed {
            revealed = touched
            applyStyles()
        }
        matchTyping()
    }

    private func applyStyles() {
        guard let textStorage, let layout = layoutManager as? BlockLayout else { return }
        textStorage.beginEditing()
        textStorage.setAttributes(Self.plain, range: NSRange(location: 0, length: textStorage.length))
        for line in markup.lines { style(line, in: textStorage) }
        for (index, span) in markup.spans.enumerated() {
            style(span, shown: revealed.contains(index), in: textStorage)
        }
        for block in markup.codeBlocks {
            for part in CodeColors.parts(of: text.substring(with: block.code), language: block.language) {
                textStorage.addAttribute(.foregroundColor, value: part.color,
                                         range: NSRange(location: block.code.location + part.range.location, length: part.range.length))
            }
        }
        textStorage.endEditing()
        // Words can be marked before the rest of the line makes them code.
        for range in code { layout.removeTemporaryAttribute(.spellingState, forCharacterRange: range) }
        layout.decorations = markup.quotes.map { Decoration(kind: .bar, range: $0) } + markup.codeBlocks.map {
            Decoration(kind: .box(label: $0.language == nil && !isOn($0.opening) ? "text" : nil, inset: 2.5), range: $0.range)
        }
        needsDisplay = true
        matchTyping()
    }

    private func isOn(_ range: NSRange) -> Bool {
        let place = selectedRange()
        return place.location <= NSMaxRange(range) && NSMaxRange(place) >= range.location
    }

    private func style(_ line: Markup.Line, in storage: NSTextStorage) {
        // Includes the line break, so the whole paragraph has one style.
        let whole = (storage.string as NSString).lineRange(for: line.range)
        let marker = NSRange(location: line.range.location, length: line.marker)
        switch line.kind {
        case .text: break
        case .quote:
            storage.addAttribute(.paragraphStyle, value: Self.quoted, range: whole)
            hide(marker, in: storage)
        case .heading(let level):
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: [1: 20, 2: 18][level] ?? 16, weight: .semibold), range: whole)
        case .item:
            let width = (storage.string as NSString).substring(with: marker).size(withAttributes: [.font: Self.font]).width
            storage.addAttribute(.paragraphStyle, value: Self.paragraph(indent: 0, hanging: ceil(width)), range: whole)
            storage.addAttribute(.foregroundColor, value: Self.dim, range: marker)
        case .code:
            storage.addAttributes([.font: Self.codeFont, .paragraphStyle: Self.coded], range: whole)
        case .opening, .closing:
            storage.addAttributes([.font: Self.labelFont, .foregroundColor: Self.dim, .baselineOffset: line.kind == .opening ? 5 : 0,
                                   .paragraphStyle: line.kind == .opening ? Self.opening : Self.closing], range: whole)
            if !isOn(line.range) { hide(marker, in: storage) }
        }
    }

    private func style(_ span: Markup.Span, shown: Bool, in storage: NSTextStorage) {
        let font = storage.attribute(.font, at: span.range.location, effectiveRange: nil) as? NSFont ?? Self.font
        let inner = NSRange(location: span.range.location + span.marker, length: span.range.length - span.marker - span.end)
        switch span.kind {
        case .code:
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .regular),
                                   .codeSpan: true], range: inner)
        case .bold: storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: inner)
        case .italic: storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: inner)
        case .strike: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: inner)
        case .heading: break
        }
        let markers = [NSRange(location: span.range.location, length: span.marker),
                       NSRange(location: NSMaxRange(inner), length: span.end)]
        for marker in markers where marker.length > 0 {
            if shown { storage.addAttribute(.foregroundColor, value: Self.dim, range: marker) } else { hide(marker, in: storage) }
        }
    }

    /// Takes away the room the characters need. They stay in the text, for copying and sending.
    private func hide(_ range: NSRange, in storage: NSTextStorage) {
        for place in range.location..<NSMaxRange(range) {
            let character = NSRange(location: place, length: 1)
            let font = storage.attribute(.font, at: place, effectiveRange: nil) as? NSFont ?? Self.font
            let width = Self.width(of: text.character(at: place), in: font)
            storage.addAttributes([.kern: -width, .foregroundColor: NSColor.clear], range: character)
        }
    }

    private static var widths: [NSFont: [unichar: CGFloat]] = [:]

    private static func width(of character: unichar, in font: NSFont) -> CGFloat {
        if let known = widths[font]?[character] { return known }
        let width = NSString(characters: [character], length: 1).size(withAttributes: [.font: font]).width
        widths[font, default: [:]][character] = width
        return width
    }

    /// What is typed next looks like the rest of its line, including on an empty one.
    private func matchTyping() {
        var attributes = Self.plain
        switch currentLine?.kind {
        case .quote: attributes[.paragraphStyle] = Self.quoted
        case .code: attributes.merge([.font: Self.codeFont, .paragraphStyle: Self.coded]) { $1 }
        default: break
        }
        typingAttributes = attributes
    }
}

/// Where a message has Markdown. It covers what shows while typing, not all of the language.
private struct Markup {
    enum LineKind: Equatable { case text, quote, item, heading(Int), opening, code, closing }
    enum SpanKind { case code, bold, italic, strike, heading }

    struct Line {
        let range: NSRange
        let kind: LineKind
        /// How many characters at its start only say what kind it is.
        var marker = 0
    }

    struct Span {
        let range: NSRange
        let kind: SpanKind
        let marker: Int
        let end: Int
    }

    struct CodeBlock {
        var range: NSRange
        let opening: NSRange
        var code: NSRange
        let language: String?
    }

    private(set) var lines: [Line] = []
    private(set) var spans: [Span] = []
    private(set) var codeBlocks: [CodeBlock] = []
    private(set) var quotes: [NSRange] = []
    private(set) var length = 0

    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text) }
    private static let fence = pattern(#"^( {0,3})(`{3,}|~{3,})[ \t]*([^`\s]*)[^`]*$"#)
    private static let quote = pattern(#"^ {0,3}> ?"#)
    private static let item = pattern(#"^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)
    private static let heading = pattern(#"^(#{1,6})[ \t]+(?=\S)"#)
    private static let inline: [(kind: SpanKind, pattern: NSRegularExpression)] = [
        (.code, pattern(#"(?<!`)(`+)(?!`)(?:.+?)(?<!`)\1(?!`)"#)),
        (.bold, pattern(#"(\*\*)(?=[^\s*]).+?(?<=[^\s*])\*\*|(?<!\w)(__)(?=[^\s_]).+?(?<=[^\s_])__(?!\w)"#)),
        (.strike, pattern(#"(~~)(?=[^\s~]).+?(?<=[^\s~])~~"#)),
        (.italic, pattern(#"(?<![*\w])(\*)(?=[^\s*])[^*]+(?<=[^\s*])\*(?![*\w])|(?<![\w_])(_)(?=[^\s_])[^_]+(?<=[^\s_])_(?![\w_])"#)),
    ]

    init() {}

    init(of string: String) {
        let text = string as NSString
        length = text.length
        // A very long paste stays plain, so typing after it doesn't lag.
        guard length < 20_000 else { return }
        var place = 0
        var fenced: String?
        while true {
            var next = 0, end = 0
            text.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: place, length: 0))
            let range = NSRange(location: place, length: end - place)
            add(range, of: text, fenced: &fenced)
            // The text ends with a line break when there is an empty line after it.
            guard next < length || next == length && end < next else { break }
            place = next
        }
    }

    private mutating func add(_ range: NSRange, of text: NSString, fenced: inout String?) {
        let line = text.substring(with: range)
        let all = NSRange(location: 0, length: range.length)
        let mark = Self.fence.firstMatch(in: line, range: all)
        let ticks = mark.map { (line as NSString).substring(with: $0.range(at: 2)) }

        if let open = fenced {
            let closes = ticks.map { $0.hasPrefix(open) } == true && mark?.range(at: 3).length == 0
            lines.append(Line(range: range, kind: closes ? .closing : .code, marker: closes ? range.length : 0))
            let last = codeBlocks.count - 1
            codeBlocks[last].range.length = NSMaxRange(range) - codeBlocks[last].range.location
            if closes { fenced = nil } else { codeBlocks[last].code = NSUnionRange(codeBlocks[last].code, range) }
            return
        }
        if let mark, let ticks {
            fenced = ticks
            let name = (line as NSString).substring(with: mark.range(at: 3))
            lines.append(Line(range: range, kind: .opening, marker: NSMaxRange(mark.range(at: 2))))
            let code = NSRange(location: min(NSMaxRange(range) + 1, text.length), length: 0)
            codeBlocks.append(CodeBlock(range: range, opening: range, code: code, language: name.isEmpty ? nil : name))
            return
        }
        if let mark = Self.quote.firstMatch(in: line, range: all) {
            if lines.last?.kind == .quote {
                quotes[quotes.count - 1].length = NSMaxRange(range) - quotes[quotes.count - 1].location
            } else {
                quotes.append(range)
            }
            lines.append(Line(range: range, kind: .quote, marker: mark.range.length))
        } else if let mark = Self.item.firstMatch(in: line, range: all) {
            lines.append(Line(range: range, kind: .item, marker: mark.range.length))
        } else if let mark = Self.heading.firstMatch(in: line, range: all) {
            lines.append(Line(range: range, kind: .heading(mark.range(at: 1).length), marker: mark.range.length))
            spans.append(Span(range: range, kind: .heading, marker: mark.range.length, end: 0))
        } else {
            lines.append(Line(range: range, kind: .text))
        }
        addSpans(in: line, at: range.location, after: lines.last?.marker ?? 0)
    }

    private mutating func addSpans(in line: String, at start: Int, after marker: Int) {
        let rest = NSRange(location: marker, length: (line as NSString).length - marker)
        var code: [NSRange] = []
        for (kind, pattern) in Self.inline {
            for match in pattern.matches(in: line, range: rest) {
                let inCode = code.contains { NSIntersectionRange($0, match.range).length > 0 }
                if inCode { continue }
                if kind == .code { code.append(match.range) }
                let group = (1..<match.numberOfRanges).map { match.range(at: $0) }.first { $0.location != NSNotFound }
                guard let marks = group?.length else { continue }
                spans.append(Span(range: NSRange(location: start + match.range.location, length: match.range.length),
                                  kind: kind, marker: marks, end: marks))
            }
        }
    }

    /// The spans and code block edges that the cursor is in or beside. Their markers show.
    func touched(by selection: NSRange) -> [Int] {
        func touches(_ range: NSRange) -> Bool {
            selection.location <= NSMaxRange(range) && NSMaxRange(selection) >= range.location
        }
        return spans.indices.filter { touches(spans[$0].range) }
            + lines.indices.filter { [.opening, .closing].contains(lines[$0].kind) && touches(lines[$0].range) }.map { -1 - $0 }
    }

    /// The marker for the list item that follows one with this marker.
    static func next(after marker: String) -> String {
        var marker = marker.replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
        if let digits = marker.range(of: #"\d+"#, options: .regularExpression), let number = Int(marker[digits]) {
            marker.replaceSubrange(digits, with: String(number + 1))
        }
        return marker
    }
}
