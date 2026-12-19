import SwiftUI

/// Renders a reply's Markdown blocks. SwiftUI's own Text only formats inline styles.
struct MarkdownView: View {
    enum Kind: Equatable {
        case paragraph, quote, rule
        case heading(Int)
        case code(String?)
        case item(marker: String, depth: Int)
        case table
    }

    struct Block: Identifiable {
        let id: Int
        let kind: Kind
        var text = AttributedString()
        var rows: [[AttributedString]] = []
    }

    let blocks: [Block]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                view(for: block)
            }
        }
        .font(.system(size: 14))
        .lineSpacing(4)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(for block: Block) -> some View {
        switch block.kind {
        case .paragraph:
            wrapped(block.text)
        case .heading(let level):
            wrapped(block.text)
                .font(.system(size: [1: 20, 2: 18, 3: 16][level] ?? 14, weight: .semibold))
                .padding(.top, 4)
        case .quote:
            wrapped(block.text)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 2)
                }
        case .rule:
            Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1).padding(.vertical, 4)
        case .item(let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 14, alignment: .trailing)
                wrapped(block.text)
            }
            .padding(.leading, CGFloat(depth - 1) * 20)
            .padding(.vertical, -3)
        case .code(let language):
            codeBlock(block.text, language: language)
        case .table:
            table(block.rows)
        }
    }

    private func wrapped(_ text: AttributedString) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func codeBlock(_ text: AttributedString, language: String?) -> some View {
        let code = String(text.characters)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "text")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: code, label: "Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 28)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 11)
            }
        }
        .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.09))
        }
    }

    private func table(_ rows: [[AttributedString]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { column in
                            Text(rows[row][column])
                                .font(.system(size: 13, weight: row == 0 ? .semibold : .regular))
                                .fixedSize()
                        }
                    }
                    if row == 0 { Divider() }
                }
            }
        }
    }

    // MARK: Parsing

    static func parse(_ markdown: String) -> [Block] {
        guard let parsed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full)) else {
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
            if run.inlinePresentationIntent?.contains(.code) == true {
                piece.font = .system(size: 12.5, design: .monospaced)
                piece.backgroundColor = Color.primary.opacity(0.12)
            }

            if let table = parts.first(where: { if case .table = $0.kind { true } else { false } }) {
                let cell = parts.first?.identity
                if lastBlock != table.identity {
                    blocks.append(Block(id: blocks.count, kind: .table))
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
                blocks.append(Block(id: blocks.count, kind: kind(of: parts, marked: &markedItems), text: piece))
                lastBlock = identity
            }
        }
        for index in blocks.indices {
            if case .code = blocks[index].kind {
                while blocks[index].text.characters.last?.isNewline == true {
                    blocks[index].text.characters.removeLast()
                }
            }
        }
        return blocks
    }

    private static func kind(of parts: [PresentationIntent.IntentType], marked: inout Set<Int>) -> Kind {
        var depth = 0
        var item: (identity: Int, ordinal: Int, ordered: Bool)?
        var quoted = false
        for (index, part) in parts.enumerated() {
            switch part.kind {
            case .header(let level): return .heading(level)
            case .codeBlock(let language): return .code(language)
            case .thematicBreak: return .rule
            case .blockQuote: quoted = true
            case .orderedList, .unorderedList: depth += 1
            case .listItem(let ordinal) where item == nil:
                let list = parts.indices.contains(index + 1) ? parts[index + 1].kind : .unorderedList
                item = (part.identity, ordinal, list == .orderedList)
            default: break
            }
        }
        if let item {
            // Later paragraphs of the same item line up with it but don't repeat its marker.
            let first = marked.insert(item.identity).inserted
            return .item(marker: !first ? "" : item.ordered ? "\(item.ordinal)." : "•", depth: max(depth, 1))
        }
        return quoted ? .quote : .paragraph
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
