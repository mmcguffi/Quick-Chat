import SwiftUI

/// Renders a message's Markdown blocks, spaced and styled like T3 Code's. SwiftUI's own Text only formats
/// inline styles.
struct MarkdownView: View {
    enum Kind: Equatable {
        case paragraph, rule
        case heading(Int)
        case code(String?)
        case item(marker: String, depth: Int)
        case task(done: Bool, depth: Int)
        case table
    }

    struct Block: Identifiable {
        let id: Int
        var kind: Kind
        var text = AttributedString()
        var rows: [[AttributedString]] = []
        /// The quote this block is part of.
        var quote: Int?
        /// How many lists a code block is in.
        var depth = 0
    }

    /// Blocks of the same quote, or a single block.
    private struct Group: Identifiable {
        var blocks: [Block]
        var id: Int { blocks[0].id }
    }

    let blocks: [Block]
    /// Whether the user wrote this, which makes quotes stand out as cards.
    var typed = false

    private var groups: [Group] {
        blocks.reduce(into: []) { groups, block in
            if let quote = block.quote, groups.last?.blocks[0].quote == quote {
                groups[groups.count - 1].blocks.append(block)
            } else {
                groups.append(Group(blocks: [block]))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(groups) { group in
                if group.blocks[0].quote == nil {
                    view(for: group.blocks[0])
                } else {
                    quote(group.blocks)
                }
            }
        }
        .font(.system(size: 14))
        .lineSpacing(4)
        .textSelection(.enabled)
        .tint(Color(red: 0.45, green: 0.68, blue: 1))
        .frame(maxWidth: typed ? nil : .infinity, alignment: .leading)
    }

    @ViewBuilder private func quote(_ blocks: [Block]) -> some View {
        let content = VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { view(for: $0) }
        }
        if typed {
            content
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            content
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 2)
                }
        }
    }

    @ViewBuilder private func view(for block: Block) -> some View {
        switch block.kind {
        case .paragraph:
            wrapped(block.text)
        case .heading(let level):
            wrapped(block.text)
                .font(.system(size: [1: 20, 2: 18, 3: 16][level] ?? 14, weight: .semibold))
                .padding(.top, block.id == 0 ? 0 : 6)
        case .rule:
            Rectangle().fill(Color.primary.opacity(0.2)).frame(height: 1).padding(.vertical, 4)
        case .item(let marker, let depth):
            item(block.text, depth: depth) {
                Text(marker).monospacedDigit().foregroundStyle(.secondary)
            }
        case .task(let done, let depth):
            item(block.text, depth: depth) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(done ? "Done" : "To do")
            }
        case .code(let language):
            CodeBlock(text: block.text, language: language)
                .padding(.leading, CGFloat(block.depth) * 20)
        case .table:
            table(block.rows).padding(.vertical, 3)
        }
    }

    private func wrapped(_ text: AttributedString) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func item(_ text: AttributedString, depth: Int, @ViewBuilder marker: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker().frame(minWidth: 14, alignment: .trailing)
            wrapped(text)
        }
        .padding(.leading, CGFloat(depth - 1) * 20)
        .padding(.vertical, -3)
    }

    /// Text wraps in a small table. One with many columns scrolls sideways instead.
    @ViewBuilder private func table(_ rows: [[AttributedString]]) -> some View {
        if rows.first?.count ?? 0 > 4 {
            ScrollView(.horizontal, showsIndicators: false) { grid(rows, wraps: false) }
        } else {
            ViewThatFits(in: .horizontal) {
                grid(rows, wraps: false)
                grid(rows, wraps: true)
            }
        }
    }

    private func grid(_ rows: [[AttributedString]], wraps: Bool) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 7) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        Text(rows[row][column])
                            .font(.system(size: 13, weight: row == 0 ? .semibold : .regular))
                            .fixedSize(horizontal: !wraps, vertical: true)
                    }
                }
                Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)
            }
        }
    }

    // MARK: Parsing

    /// Holds the place of spaces that Markdown would drop.
    private static let space: Character = "\u{E000}"

    /// What the user typed keeps its line breaks and indentation, which Markdown would otherwise drop.
    @MainActor static func parse(_ markdown: String, typed: Bool = false) -> [Block] {
        let source = typed ? keepingIndents(markdown) : markdown
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)) else {
            return [Block(id: 0, kind: .paragraph, text: AttributedString(markdown))]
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
            if run.inlinePresentationIntent?.contains(.code) == true {
                piece.font = .system(size: 12.5, design: .monospaced)
                piece.backgroundColor = Color.primary.opacity(0.12)
            }
            let quote = parts.last { $0.kind == .blockQuote }?.identity

            if let table = parts.first(where: { if case .table = $0.kind { true } else { false } }) {
                let cell = parts.first?.identity
                if lastBlock != table.identity {
                    blocks.append(Block(id: blocks.count, kind: .table, quote: quote))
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
                let depth = parts.filter { [.orderedList, .unorderedList].contains($0.kind) }.count
                blocks.append(Block(id: blocks.count, kind: kind(of: parts, depth: depth, typed: typed, marked: &markedItems),
                                    text: piece, quote: quote, depth: depth))
                lastBlock = identity
            }
        }
        for index in blocks.indices { finish(&blocks[index]) }
        return blocks
    }

    @MainActor private static func finish(_ block: inout Block) {
        switch block.kind {
        case .code(let language):
            while block.text.characters.last?.isNewline == true { block.text.characters.removeLast() }
            block.text = colored(String(block.text.characters), language: language)
        case .paragraph:
            while block.text.characters.last?.isNewline == true { block.text.characters.removeLast() }
        case .item(let marker, let depth) where !marker.isEmpty:
            let start = String(block.text.characters.prefix(4)).lowercased()
            guard start == "[ ] " || start == "[x] " else { return }
            block.kind = .task(done: start == "[x] ", depth: depth)
            block.text.characters.removeFirst(4)
        default: break
        }
    }

    /// Finished blocks are asked for again each time more of a reply arrives.
    private static let coloredBlocks = NSCache<NSString, NSAttributedString>()

    @MainActor private static func colored(_ code: String, language: String?) -> AttributedString {
        let key = (language ?? "") + "\n" + code as NSString
        if let known = coloredBlocks.object(forKey: key) { return AttributedString(known) }
        let text = NSMutableAttributedString(string: code)
        for part in CodeColors.parts(of: code, language: language) {
            text.addAttribute(.foregroundColor, value: part.color, range: part.range)
        }
        coloredBlocks.setObject(text, forKey: key)
        return AttributedString(text)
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

private struct CodeBlock: View {
    let text: AttributedString
    let language: String?
    @State private var wraps = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(language ?? "text")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button { wraps.toggle() } label: {
                    Image(systemName: "arrow.turn.down.left")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(wraps ? .primary : .secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Wrap lines")
                .accessibilityAddTraits(wraps ? .isSelected : [])
                .help(wraps ? "Don’t wrap lines" : "Wrap lines")
                CopyButton(text: String(text.characters), label: "Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 28)
            if wraps {
                code.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { code.fixedSize() }
            }
        }
        .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.09))
        }
    }

    private var code: some View {
        Text(text)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.bottom, 11)
    }
}

struct CopyButton: View {
    let text: String
    let label: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : label)
        .help(copied ? "Copied" : label)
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
