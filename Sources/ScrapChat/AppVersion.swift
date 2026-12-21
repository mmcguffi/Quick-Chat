import Foundation

/// Which release this is. scripts/build.sh fills it in from the release tags, such as v3.
enum AppVersion {
    /// The commit it was built from, when that isn't a release itself.
    static let commitKey = "ScrapChatCommit"

    static let text = describe(Bundle.main.infoDictionary ?? [:])

    static func describe(_ info: [String: Any]) -> String {
        guard let version = info["CFBundleShortVersionString"] as? String, let number = Int(version), number > 0 else {
            return "Development build"
        }
        return "Version \(number)" + ((info[commitKey] as? String).map { " + changes (\($0))" } ?? "")
    }
}
