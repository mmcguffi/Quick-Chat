import AppKit

extension NSAttributedString.Key {
    /// What to put on the clipboard in place of this text, such as "- " for a bullet.
    static let copied = NSAttributedString.Key("QuickChatCopied")
    /// Code within a sentence, which gets a rounded background.
    static let codeSpan = NSAttributedString.Key("QuickChatCodeSpan")
}

/// Something drawn behind a range of text.
struct Decoration {
    enum Kind: Equatable {
        case bar, card, rule
        /// The label names code that has no language in its text.
        case box(label: String? = nil, inset: CGFloat = 0)
    }

    let kind: Kind
    var range: NSRange
    var indent: CGFloat = 0
}

/// Draws the bars, boxes and lines of Markdown behind its text.
final class BlockLayout: NSLayoutManager {
    var decorations: [Decoration] = []

    override func drawBackground(forGlyphRange shown: NSRange, at origin: NSPoint) {
        let visible = characterRange(forGlyphRange: shown, actualGlyphRange: nil)
        for decoration in decorations
        where decoration.range.location <= NSMaxRange(visible) && NSMaxRange(decoration.range) >= visible.location {
            draw(decoration, at: origin)
        }
        drawCodeSpans(in: visible, at: origin)
        super.drawBackground(forGlyphRange: shown, at: origin)
    }

    private func draw(_ decoration: Decoration, at origin: NSPoint) {
        guard var area = area(of: decoration.range) else { return }
        area = area.offsetBy(dx: origin.x, dy: origin.y)
        area.origin.x += decoration.indent
        area.size.width -= decoration.indent
        switch decoration.kind {
        case .bar:
            NSColor.white.withAlphaComponent(0.35).setFill()
            NSRect(x: area.minX, y: area.minY + 1, width: 2, height: area.height - 2).fill()
        case .card:
            // As wide as its text.
            let text = usedWidth(of: decoration.range)
            NSColor.black.withAlphaComponent(0.30).setFill()
            NSBezierPath(roundedRect: NSRect(x: area.minX, y: area.minY, width: min(text + 10, area.width), height: area.height),
                         xRadius: 9, yRadius: 9).fill()
        case .rule:
            NSColor.white.withAlphaComponent(0.2).setFill()
            NSRect(x: area.minX, y: area.midY, width: area.width, height: 1).fill()
        case .box(let label, let inset):
            let box = NSBezierPath(roundedRect: area.insetBy(dx: 0.5, dy: max(inset, 0.5)), xRadius: 9, yRadius: 9)
            NSColor.black.withAlphaComponent(0.30).setFill()
            box.fill()
            NSColor.white.withAlphaComponent(0.09).setStroke()
            box.stroke()
            (label as NSString?)?.draw(at: NSPoint(x: area.minX + 12, y: area.minY + 8), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.55),
            ])
        }
    }

    private func drawCodeSpans(in visible: NSRange, at origin: NSPoint) {
        guard let textStorage, let container = textContainers.first else { return }
        NSColor.white.withAlphaComponent(0.12).setFill()
        textStorage.enumerateAttribute(.codeSpan, in: visible) { value, range, _ in
            guard value != nil, let font = textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, inLine, _ in
                let part = NSIntersectionRange(glyphs, inLine)
                guard part.length > 0 else { return }
                let span = self.boundingRect(forGlyphRange: part, in: container)
                let baseline = line.minY + self.location(forGlyphAt: part.location).y
                NSBezierPath(roundedRect: NSRect(x: origin.x + span.minX - 2, y: origin.y + baseline - font.ascender - 1,
                                                 width: span.width + 4, height: font.ascender - font.descender + 2),
                             xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    /// The full lines that the characters are on, as wide as the view.
    func area(of range: NSRange) -> NSRect? {
        guard let container = textContainers.first, let length = textStorage?.length, NSMaxRange(range) <= length else { return nil }
        var area: NSRect?
        if range.length > 0 {
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { line, _, _, _, _ in
                area = area?.union(line) ?? line
            }
        }
        // An empty last line has no characters of its own.
        if NSMaxRange(range) == length, extraLineFragmentTextContainer != nil, range.length == 0 || textStorage?.string.hasSuffix("\n") == true {
            area = area?.union(extraLineFragmentRect) ?? extraLineFragmentRect
        }
        return area.map { NSRect(x: 0, y: $0.minY, width: container.size.width, height: $0.height) }
    }

    /// The width that the characters fill. `usedRect` always has the width of the view.
    func usedWidth(of range: NSRange) -> CGFloat {
        var width: CGFloat = 0
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { _, used, _, _, _ in
            width = max(width, used.maxX)
        }
        return width
    }
}
