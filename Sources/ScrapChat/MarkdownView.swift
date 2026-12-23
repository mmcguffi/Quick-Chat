import SwiftUI

/// A message's Markdown as styled text, with the spacing T3 Code uses.
@MainActor
final class RichText {
    private enum Kind: Equatable {
        case paragraph, rule
        case heading(Int)
        case code(String?)
        case item(marker: String, depth: Int)
        case task(done: Bool, depth: Int)
        case table

        var isItem: Bool {
            switch self {
            case .item, .task: true
            default: false
            }
        }
    }

    private struct Block: Equatable {
        var kind: Kind
        var text = AttributedString()
        var rows: [[AttributedString]] = []
        /// The quote this block is part of.
        var quote: Int?
        /// How many lists it is in, and the outermost one.
        var depth = 0
        var list: Int?
    }

    static let empty = RichText("")

    /// One for each block, which together make up the text.
    private(set) var pieces: [NSAttributedString] = []
    private(set) var extras = Extras()
    private let blocks: [Block]
    /// The extras as they were before each block.
    private var steps: [Extras] = []
    private let typed: Bool

    /// What goes with the text so far.
    struct Extras {
        var decorations: [Decoration] = []
        /// Each code block's place and what its button copies.
        var code: [(range: NSRange, text: String)] = []
        /// Whether something in it needs the full width.
        var fills = false
        /// Room to leave on the right of its longest line.
        var trailing: CGFloat = 0
        fileprivate var length = 0
    }

    /// What the user typed keeps its line breaks and indentation, and its quotes stand out as cards.
    /// A growing reply passes its earlier text, so only its new blocks have to be styled.
    init(_ markdown: String, typed: Bool = false, growing earlier: RichText? = nil) {
        self.typed = typed
        blocks = Self.blocks(of: markdown, typed: typed)
        if let earlier, earlier.typed == typed {
            // A block's end can depend on the one after it.
            let same = max(zip(earlier.blocks, blocks).prefix { $0 == $1 }.count - 1, 0)
            pieces = Array(earlier.pieces.prefix(same))
            steps = Array(earlier.steps.prefix(same))
            if same > 0 { extras = earlier.steps[same] }
        }
        for index in pieces.count..<blocks.count {
            steps.append(extras)
            let block = blocks[index]
            add(block, after: index > 0 ? blocks[index - 1] : nil,
                endsQuote: block.quote != nil && block.quote != (index + 1 < blocks.count ? blocks[index + 1].quote : nil))
        }
    }

    // MARK: Styling

    private static let lineSpacing: CGFloat = 4
    private static let quoteIndent: CGFloat = 12
    private static let cardPadding: CGFloat = 10
    private static let primary = NSColor.white
    private static let secondary = NSColor.white.withAlphaComponent(0.74)
    private typealias Attributes = [NSAttributedString.Key: Any]

    private func add(_ block: Block, after last: Block?, endsQuote: Bool) {
        let piece = NSMutableAttributedString()
        let inCard = typed && block.quote != nil
        let startsQuote = block.quote != nil && block.quote != last?.quote
        if let last {
            piece.append(NSAttributedString(string: "\n", attributes: [.font: Self.font(14)]))
            let gap = gap(from: last, to: block)
            if gap > 0 { piece.append(NSAttributedString(string: "\n", attributes: Self.line(height: gap))) }
        }
        let indent = block.quote == nil ? 0 : inCard ? Self.cardPadding : Self.quoteIndent
        let start = extras.length + piece.length
        if inCard, startsQuote { piece.append(Self.padding(7, endsLine: true)) }
        let first = extras.length + piece.length

        switch block.kind {
        case .paragraph:
            piece.append(inline(block.text, size: inCard ? 13 : 14, color: inCard ? Self.secondary : Self.primary,
                                style: paragraph(indent: indent, card: inCard)))
        case .heading(let level):
            piece.append(inline(block.text, size: [1: 20, 2: 18, 3: 16][level] ?? 14, weight: .semibold,
                                style: paragraph(indent: indent, card: inCard)))
        case .item(let marker, let depth):
            let text = NSAttributedString(string: marker, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular), .foregroundColor: Self.secondary,
            ])
            let dash = marker.isEmpty ? "" : marker.last == "." ? marker + " " : "- "
            addItem(block.text, marker: text, copied: dash, depth: depth, indent: indent, card: inCard, to: piece)
        case .task(let done, let depth):
            let box = NSTextAttachment()
            box.image = NSImage(systemSymbolName: done ? "checkmark.square.fill" : "square", accessibilityDescription: done ? "Done" : "To do")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: done ? [.black, Self.secondary] : [Self.secondary])))
            box.bounds = NSRect(x: 0, y: -2, width: 14, height: 14)
            addItem(block.text, marker: NSAttributedString(attachment: box), copied: done ? "- [x] " : "- [ ] ", depth: depth,
                    indent: indent, card: inCard, to: piece)
        case .code(let language):
            addCode(String(block.text.characters), language: language, indent: indent + CGFloat(block.depth) * 20, to: piece, at: first)
        case .rule:
            var line = Self.line(height: 9)
            line[.copied] = "---"
            piece.append(NSAttributedString(string: "\u{200B}", attributes: line))
            extras.decorations.append(Decoration(kind: .rule, range: NSRange(location: first, length: 1), indent: indent))
            extras.fills = true
        case .table:
            addTable(block.rows, to: piece)
            extras.fills = true
        }

        if inCard, endsQuote {
            piece.append(NSAttributedString(string: "\n", attributes: [.font: Self.font(13), .copied: ""]))
            // The last line already has some room under it.
            piece.append(Self.padding(7 - Self.lineSpacing, endsLine: false))
            extras.trailing = Self.cardPadding
        }
        let end = extras.length + piece.length
        if startsQuote {
            extras.decorations.append(Decoration(kind: typed ? .card : .bar, range: NSRange(location: start, length: end - start)))
        } else if block.quote != nil, let index = extras.decorations.lastIndex(where: { [.card, .bar].contains($0.kind) }) {
            extras.decorations[index].range.length = end - extras.decorations[index].range.location
        }
        pieces.append(piece)
        extras.length = end
    }

    private func gap(from last: Block, to next: Block) -> CGFloat {
        if last.kind.isItem, next.kind.isItem, last.list == next.list { return 0 }
        var gap: CGFloat = 10
        if case .heading = next.kind { gap = 16 }
        if typed, last.quote != nil, last.quote != next.quote { return gap }
        return switch last.kind {
        case .code, .rule, .table: gap
        default: gap - Self.lineSpacing
        }
    }

    private static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    /// A line of a fixed height, for the space between and inside blocks.
    private static func line(height: CGFloat, indent: CGFloat = 0) -> Attributes {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.firstLineHeadIndent = indent
        return [.font: font(1), .paragraphStyle: style]
    }

    private static func padding(_ height: CGFloat, endsLine: Bool) -> NSAttributedString {
        var line = line(height: height)
        line[.copied] = ""
        return NSAttributedString(string: "\u{200B}" + (endsLine ? "\n" : ""), attributes: line)
    }

    private func paragraph(indent: CGFloat, card: Bool = false) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Self.lineSpacing
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.tailIndent = card ? -Self.cardPadding : 0
        return style
    }

    private func inline(_ text: AttributedString, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = primary,
                        style: NSParagraphStyle) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attributes: Attributes = [.foregroundColor: color, .paragraphStyle: style]
            if intent.contains(.code) {
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: size * 0.9, weight: weight)
                attributes[.codeSpan] = true
            } else {
                var font = Self.font(size, intent.contains(.stronglyEmphasized) ? .bold : weight)
                if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                attributes[.font] = font
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            // A line break stays inside its paragraph, so list items keep their indent after it.
            for (index, line) in String(text[run.range].characters).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { result.append(NSAttributedString(string: "\u{2028}", attributes: attributes.merging([.copied: "\n"]) { $1 })) }
                result.append(NSAttributedString(string: String(line), attributes: attributes))
            }
        }
        return result
    }

    private func addItem(_ text: AttributedString, marker: NSAttributedString, copied: String, depth: Int, indent: CGFloat, card: Bool,
                         to piece: NSMutableAttributedString) {
        let start = indent + CGFloat(depth - 1) * 20
        let width = max(14, ceil(marker.size().width))
        let style = paragraph(indent: start, card: card)
        style.headIndent = start + width + 8
        if marker.length == 0 {
            // A later paragraph of the same item.
            style.firstLineHeadIndent = style.headIndent
        } else {
            style.tabStops = [NSTextTab(textAlignment: .right, location: start + width), NSTextTab(textAlignment: .left, location: start + width + 8)]
            let line = NSMutableAttributedString(string: "\t")
            line.append(marker)
            line.append(NSAttributedString(string: "\t"))
            line.addAttributes([.paragraphStyle: style, .copied: String(repeating: "  ", count: depth - 1) + copied],
                               range: NSRange(location: 0, length: line.length))
            line.addAttribute(.font, value: Self.font(14), range: NSRange(location: 0, length: 1))
            line.addAttribute(.font, value: Self.font(14), range: NSRange(location: line.length - 1, length: 1))
            piece.append(line)
        }
        piece.append(inline(text, size: card ? 13 : 14, color: card ? Self.secondary : Self.primary, style: style))
    }

    private func addCode(_ code: String, language: String?, indent: CGFloat, to piece: NSMutableAttributedString, at start: Int) {
        var label = Self.line(height: 28, indent: indent + 12)
        label[.font] = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        label[.foregroundColor] = NSColor.white.withAlphaComponent(0.6)
        label[.baselineOffset] = 7
        // The name of the language isn't part of the code.
        label[.copied] = ""
        piece.append(NSAttributedString(string: (language ?? "text") + "\n", attributes: label))
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Self.lineSpacing
        style.firstLineHeadIndent = indent + 12
        style.headIndent = indent + 12
        style.tailIndent = -12
        let colored = Self.colored(code, language: language)
        colored.addAttributes([.paragraphStyle: style, .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)],
                              range: NSRange(location: 0, length: colored.length))
        piece.append(colored)
        piece.append(NSAttributedString(string: "\n", attributes: [.copied: "", .font: Self.font(12.5), .paragraphStyle: style]))
        piece.append(Self.padding(7, endsLine: false))
        let range = NSRange(location: start, length: extras.length + piece.length - start)
        extras.decorations.append(Decoration(kind: .box(), range: range, indent: indent))
        extras.code.append((range, code))
        extras.fills = true
    }

    /// Finished blocks are asked for again each time more of a reply arrives.
    private static let coloredBlocks = NSCache<NSString, NSAttributedString>()

    private static func colored(_ code: String, language: String?) -> NSMutableAttributedString {
        let key = (language ?? "") + "\n" + code as NSString
        if let known = coloredBlocks.object(forKey: key) { return NSMutableAttributedString(attributedString: known) }
        let text = NSMutableAttributedString(string: code, attributes: [.foregroundColor: primary])
        for part in CodeColors.parts(of: code, language: language) {
            text.addAttribute(.foregroundColor, value: part.color, range: part.range)
        }
        coloredBlocks.setObject(NSAttributedString(attributedString: text), forKey: key)
        return text
    }

    private func addTable(_ rows: [[AttributedString]], to piece: NSMutableAttributedString) {
        let table = NSTextTable()
        table.numberOfColumns = rows.map(\.count).max() ?? 1
        table.setContentWidth(100, type: .percentageValueType)
        for (row, cells) in rows.enumerated() {
            for column in 0..<table.numberOfColumns {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                cell.setBorderColor(.white.withAlphaComponent(0.14))
                cell.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(3, type: .absoluteValueType, for: .padding, edge: .maxY)
                if column < table.numberOfColumns - 1 { cell.setWidth(16, type: .absoluteValueType, for: .padding, edge: .maxX) }
                let style = paragraph(indent: 0)
                style.textBlocks = [cell]
                let text = column < cells.count ? cells[column] : AttributedString()
                let isLast = row == rows.count - 1 && column == table.numberOfColumns - 1
                if !text.characters.isEmpty {
                    piece.append(inline(text, size: 13, weight: row == 0 ? .semibold : .regular, style: style))
                } else if isLast {
                    piece.append(NSAttributedString(string: "\u{200B}", attributes: [.paragraphStyle: style, .copied: "", .font: Self.font(13)]))
                }
                if !isLast {
                    piece.append(NSAttributedString(string: "\n", attributes: [
                        .paragraphStyle: style, .font: Self.font(13), .copied: column == table.numberOfColumns - 1 ? "\n" : "\t",
                    ]))
                }
            }
        }
    }

    // MARK: Parsing

    /// Holds the place of spaces that Markdown would drop.
    private static let space: Character = "\u{E000}"

    private static func blocks(of markdown: String, typed: Bool) -> [Block] {
        let source = typed ? keepingIndents(markdown) : markdown
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)) else {
            return [Block(kind: .paragraph, text: AttributedString(markdown))]
        }
        var blocks: [Block] = []
        var lastBlock: Int?
        var lastCell: Int?
        var markedItems = Set<Int>()
        for run in parsed.runs {
            let parts = run.presentationIntent?.components ?? []
            var piece = AttributedString(parsed[run.range])
            piece.presentationIntent = nil
            if typed {
                if run.inlinePresentationIntent?.contains(.softBreak) == true { piece = AttributedString("\n") }
                while let place = piece.characters.firstIndex(of: space) {
                    piece.characters.replaceSubrange(place...place, with: " ")
                }
            }
            let quote = parts.last { $0.kind == .blockQuote }?.identity

            if let table = parts.first(where: { if case .table = $0.kind { true } else { false } }) {
                let cell = parts.first?.identity
                if lastBlock != table.identity {
                    blocks.append(Block(kind: .table, quote: quote))
                    lastBlock = table.identity
                    lastCell = nil
                }
                let index = blocks.count - 1
                if cell != lastCell {
                    if case .tableCell(0)? = parts.first?.kind { blocks[index].rows.append([]) }
                    if blocks[index].rows.isEmpty { blocks[index].rows.append([]) }
                    blocks[index].rows[blocks[index].rows.count - 1].append(piece)
                    lastCell = cell
                } else {
                    let row = blocks[index].rows.count - 1
                    blocks[index].rows[row][blocks[index].rows[row].count - 1] += piece
                }
                continue
            }

            let identity = parts.first?.identity
            if identity != nil, identity == lastBlock {
                blocks[blocks.count - 1].text += piece
            } else {
                let lists = parts.filter { [.orderedList, .unorderedList].contains($0.kind) }
                let depth = lists.count
                blocks.append(Block(kind: kind(of: parts, depth: depth, typed: typed, marked: &markedItems),
                                    text: piece, quote: quote, depth: depth, list: lists.last?.identity))
                lastBlock = identity
            }
        }
        for index in blocks.indices { finish(&blocks[index]) }
        return blocks
    }

    private static func finish(_ block: inout Block) {
        switch block.kind {
        case .code, .paragraph:
            while block.text.characters.last?.isNewline == true { block.text.characters.removeLast() }
        case .item(let marker, let depth) where !marker.isEmpty:
            let start = String(block.text.characters.prefix(4)).lowercased()
            guard start == "[ ] " || start == "[x] " else { return }
            block.kind = .task(done: start == "[x] ", depth: depth)
            block.text.characters.removeFirst(4)
        default: break
        }
    }

    private static func keepingIndents(_ text: String) -> String {
        var fence: String?
        var inList = false
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let content = line.drop { $0 == " " || $0 == "\t" }
            let mark = content.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                if mark.hasPrefix(open), content.dropFirst(mark.count).allSatisfy(\.isWhitespace) { fence = nil }
                return String(line)
            }
            if mark.count >= 3 {
                fence = String(mark)
                return String(line)
            }
            let isItem = content.firstMatch(of: /^(?:[-*+]|\d{1,9}[.)])\s/) != nil
            if isItem { inList = true } else if !content.isEmpty, content.count == line.count { inList = false }
            guard !inList, !content.isEmpty, !content.hasPrefix(">"), content.count < line.count else { return String(line) }
            let indent = line.dropLast(content.count).map { String(repeating: space, count: $0 == "\t" ? 4 : 1) }.joined()
            return indent + content
        }.joined(separator: "\n")
    }

    private static func kind(of parts: [PresentationIntent.IntentType], depth: Int, typed: Bool, marked: inout Set<Int>) -> Kind {
        var item: (identity: Int, ordinal: Int, ordered: Bool)?
        for (index, part) in parts.enumerated() {
            switch part.kind {
            case .header(let level): return .heading(level)
            case .codeBlock(let info): return .code(info.flatMap { $0.split(separator: " ").first.map(String.init) })
            case .thematicBreak: return .rule
            case .listItem(let ordinal) where item == nil:
                let list = parts.indices.contains(index + 1) ? parts[index + 1].kind : .unorderedList
                item = (part.identity, ordinal, list == .orderedList)
            default: break
            }
        }
        guard let item else { return .paragraph }
        // Later paragraphs of the same item line up with it but don't repeat its marker.
        guard marked.insert(item.identity).inserted else { return .item(marker: "", depth: max(depth, 1)) }
        let marker = if item.ordered {
            // Nested lists count in letters, but what the user typed keeps its numbers.
            (depth == 2 && !typed && item.ordinal <= 26 ? String(UnicodeScalar(UInt8(96 + item.ordinal))) : "\(item.ordinal)") + "."
        } else {
            depth < 2 ? "•" : depth == 2 ? "◦" : "▪"
        }
        return .item(marker: marker, depth: max(depth, 1))
    }
}

struct CopyButton: View {
    let text: String
    let label: String
    @State private var copied = false

    var body: some View {
        let title = copied ? "Copied" : label
        MessageActionButton(symbol: copied ? "checkmark" : "square.on.square", label: title, hint: title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }
}

struct MessageActionButton: View {
    let symbol: String
    let label: String
    let hint: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        if #available(macOS 15, *) {
            button.pointerStyle(enabled ? .link : nil)
        } else {
            button
                .onChange(of: hovered && enabled) {
                    (hovered && enabled ? NSCursor.pointingHand : NSCursor.arrow).set()
                }
                .onDisappear {
                    if hovered && enabled { NSCursor.arrow.set() }
                }
        }
    }

    private var button: some View {
        let highlighted = hovered && enabled
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(highlighted ? .primary : .secondary)
                .frame(width: 24, height: 22)
                .background(Color.primary.opacity(highlighted ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
        .help(hint)
    }
}

/// A band of light moves across the label while a reply is on its way.
struct ShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = Text(text).font(.system(size: 13))
        if reduceMotion {
            label.foregroundStyle(.secondary)
        } else {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                let center = phase * 1.8 - 0.4
                label.foregroundStyle(LinearGradient(
                    stops: [.init(color: .white.opacity(0.42), location: min(max(center - 0.3, 0), 1)),
                            .init(color: .white, location: min(max(center, 0), 1)),
                            .init(color: .white.opacity(0.42), location: min(max(center + 0.3, 0), 1))],
                    startPoint: .leading, endPoint: .trailing))
            }
        }
    }
}
