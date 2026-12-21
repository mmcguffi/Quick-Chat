// swift-tools-version: 6.0

import PackageDescription

// One app with no dependencies. `make` turns the program this builds into scrap chat.app.
let package = Package(name: "ScrapChat", platforms: [.macOS("14.0")], targets: [.executableTarget(name: "ScrapChat")])
