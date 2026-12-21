import AppKit

// Claude Code and Codex start this program again to read files for a chat.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == FileTools.argument {
    FileTools.serve(sharedList: CommandLine.arguments[2])
}

EarlierName.moveIn()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
