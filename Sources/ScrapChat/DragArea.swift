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

    override func mouseDown(with event: NSEvent) {
        // As a click beside highlighted text does anywhere else.
        (window?.firstResponder as? MessageTextView)?.setSelectedRange(NSRange(location: 0, length: 0))
        window?.performDrag(with: event)
    }
}
