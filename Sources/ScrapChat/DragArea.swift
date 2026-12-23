import SwiftUI

extension View {
    /// Lets the empty parts of scrolling content move the panel.
    func dragsPanel() -> some View { background(DragArea()) }
}

/// macOS moves the panel by its background, but never where a scroll bar can appear or beside a message's text.
/// Those clicks end up in a `DragView` instead.
private struct DragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

final class DragView: NSView {
    // One drag is enough while another app has the keyboard.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let place = superview?.convert(point, to: nil) ?? point
        return (window as? ChatPanel)?.resizes(at: place) == true ? nil : super.hitTest(point)
    }

    /// The menu of what is around it. Without one, Control-click would start a drag.
    override func menu(for event: NSEvent) -> NSMenu? {
        super.menu(for: event) ?? superview?.menu(for: event) ?? window?.contentView?.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        let highlighted = window?.firstResponder as? NSTextView
        if event.modifierFlags.contains(.shift), let highlighted, highlighted === superview, highlighted.selectedRange().length > 0 {
            // Extends the highlighting to here.
            return highlighted.mouseDown(with: event)
        }
        // As a click beside highlighted text does anywhere else.
        if let highlighted, !highlighted.isEditable { highlighted.setSelectedRange(NSRange(location: 0, length: 0)) }
        window?.performDrag(with: event)
    }
}
