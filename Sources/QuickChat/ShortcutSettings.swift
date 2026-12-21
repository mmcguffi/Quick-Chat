import AppKit
import SwiftUI

/// A window listing every keyboard shortcut, where the changeable ones can be set, like T3 Code's keybindings.
@MainActor
final class ShortcutSettings: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func open() {
        if window == nil {
            let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 640),
                                        styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                        backing: .buffered, defer: false)
            window.title = "Keyboard Shortcuts"
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.minSize = NSSize(width: 460, height: 360)
            window.contentView = NSHostingView(rootView: ShortcutsView(shortcuts: .shared))
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // The shortcut that opens Quick Chat is off while one is being typed, so leaving the window ends that.
    func windowDidResignKey(_ notification: Notification) { Shortcuts.shared.recording = false }
    func windowWillClose(_ notification: Notification) { Shortcuts.shared.recording = false }
}

struct ShortcutsView: View {
    @ObservedObject var shortcuts: Shortcuts
    @State private var search = ""
    /// The command and the shortcut being typed. A nil index adds one.
    @State private var recording: (action: ShortcutAction, index: Int?)?
    @State private var notes: [ShortcutAction: String] = [:]
    @State private var monitor: Any?

    private var actions: [ShortcutAction] {
        ShortcutAction.allCases.filter { matches($0.title, $0.detail ?? "", shortcuts.keys($0).map(\.label).joined(separator: " ")) }
    }
    private var fixed: [FixedShortcut] { FixedShortcut.all.filter { matches($0.title, $0.keys.joined(separator: " ")) } }

    private func matches(_ texts: String...) -> Bool {
        let words = search.lowercased().split(separator: " ")
        let text = texts.joined(separator: " ").lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search shortcuts", text: $search)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Button("Reset All") {
                    stopRecording()
                    notes = [:]
                    shortcuts.resetAll()
                }
                .disabled(shortcuts.custom.isEmpty)
                .help("Go back to the shortcuts Quick Chat started with")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let problem = shortcuts.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                    }
                    if !actions.isEmpty {
                        heading("Commands", "Click a shortcut to change it, then type the new keys. Esc cancels.")
                        ForEach(actions) { row($0) }
                    }
                    if !fixed.isEmpty {
                        heading("Built In", "These keys always work the same way.")
                        ForEach(fixed) { fixedRow($0) }
                    }
                    if actions.isEmpty && fixed.isEmpty {
                        Text("No shortcuts match “\(search)”.")
                            .foregroundStyle(.secondary)
                            .padding(16)
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .frame(minWidth: 460, minHeight: 360)
        .onDisappear { stopRecording() }
        .onChange(of: shortcuts.recording) { _, active in
            if !active && recording != nil { stopRecording() }
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }

    private func row(_ action: ShortcutAction) -> some View {
        let keys = shortcuts.keys(action)
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title).font(.system(size: 13))
                if let note = notes[action] {
                    Text(note).font(.system(size: 11)).foregroundStyle(.orange)
                } else if let detail = action.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            ForEach(Array(keys.enumerated()), id: \.offset) { index, combo in
                if isRecording(action, index) {
                    recordingChip
                } else {
                    KeyChip(label: combo.label, onChange: { startRecording(action, index) },
                            onRemove: { notes[action] = nil; shortcuts.remove(action, at: index) })
                }
            }
            if isRecording(action, nil) {
                recordingChip
            } else if keys.isEmpty {
                Button { startRecording(action, nil) } label: {
                    Text("Unassigned")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3])))
                }
                .buttonStyle(.plain)
                .help("No keyboard shortcut assigned. Click to set one.")
            } else {
                Button { startRecording(action, nil) } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Add another shortcut")
                .accessibilityLabel("Add shortcut for \(action.title)")
            }
            Button {
                notes[action] = nil
                stopRecording()
                shortcuts.reset(action)
            } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(shortcuts.isCustom(action) ? 1 : 0)
            .disabled(!shortcuts.isCustom(action))
            .help("Reset to \(action.defaults.map(\.label).joined(separator: " and "))")
            .accessibilityLabel("Reset \(action.title)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }

    private func fixedRow(_ shortcut: FixedShortcut) -> some View {
        HStack(spacing: 6) {
            Text(shortcut.title).font(.system(size: 13)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            ForEach(shortcut.keys, id: \.self) { KeyCap(label: $0, dim: true) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var recordingChip: some View {
        Text("Type shortcut…")
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Color.accentColor.opacity(0.35), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1))
            .onTapGesture { stopRecording() }
    }

    private func isRecording(_ action: ShortcutAction, _ index: Int?) -> Bool {
        recording?.action == action && recording?.index == index
    }

    private func startRecording(_ action: ShortcutAction, _ index: Int?) {
        stopRecording()
        notes[action] = nil
        recording = (action, index)
        shortcuts.recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let combo = KeyCombo(event)
            let taken = MainActor.assumeIsolated { () -> Bool in
                guard let (action, index) = recording else { return false }
                // Modifier keys alone come as flag changes, so this is a whole shortcut. Esc cancels.
                if !(combo.code == 53 && combo.flags.isEmpty) {
                    notes[action] = shortcuts.set(action, at: index, to: combo)
                }
                stopRecording()
                return true
            }
            return taken ? nil : event
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        shortcuts.recording = false
    }
}

/// A shortcut that can be clicked to change it, with a button to remove it on hover.
private struct KeyChip: View {
    let label: String
    let onChange: () -> Void
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onChange) { KeyCap(label: label, dim: false) }
                .buttonStyle(.plain)
                .help("Click to change")
                .accessibilityLabel("\(label), click to change")
            if hovered {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .frame(width: 16, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove this shortcut")
                .accessibilityLabel("Remove \(label)")
            }
        }
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Change…", action: onChange)
            Button("Remove", action: onRemove)
        }
    }
}

private struct KeyCap: View {
    let label: String
    let dim: Bool

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(dim ? .secondary : .primary)
            .padding(.horizontal, 8)
            .frame(minWidth: 26, minHeight: 24)
            .background(Color.primary.opacity(dim ? 0.06 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
