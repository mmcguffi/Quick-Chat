import Foundation

/// A private T3 server on this Mac with its own data folder.
@MainActor
final class T3Server {
    static let protocolVersion = "2"

    let home: URL
    private(set) var address = URL(string: "http://127.0.0.1")!
    private let cli: T3CLI
    private let secret = T3Server.id() + T3Server.id()
    private var process: Process?
    private var access = ""
    var isRunning: Bool { process?.isRunning == true }

    init(home: URL, cli: T3CLI) {
        self.home = home
        self.cli = cli
    }

    static func id() -> String { UUID().uuidString.lowercased() }

    /// Returns once the server is ready for requests.
    func start(onExit: @escaping @Sendable () -> Void = {}) async throws {
        let port = Int.random(in: 49152...65535)
        address = URL(string: "http://127.0.0.1:\(port)")!
        let process = cli.process(["serve", "--base-dir", home.path, "--bootstrap-fd", "0", cli.folder.path])
        process.environment?["T3CODE_HOME"] = home.path
        process.environment?[ChatTools.overridingVariable] = nil
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Passed in privately, the way T3 Code's window signs in to its own server.
        let bootstrap = Pipe()
        process.standardInput = bootstrap
        try bootstrap.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: [
            "mode": "desktop", "noBrowser": true, "host": "127.0.0.1", "port": port, "t3Home": home.path,
            "desktopBootstrapToken": secret, "tailscaleServeEnabled": false, "tailscaleServePort": 443,
        ]))
        try bootstrap.fileHandleForWriting.close()
        process.terminationHandler = { _ in onExit() }
        try process.run()
        self.process = process
        try await signIn()
    }

    func stop() {
        if isRunning { process?.terminate() }
    }

    func finishStopping() async {
        for _ in 0..<50 where isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func signIn() async throws {
        var request = URLRequest(url: address.appending(path: "oauth/token"))
        request.httpMethod = "POST"
        request.httpBody = Data([
            "grant_type=urn:ietf:params:oauth:grant-type:token-exchange",
            "subject_token=" + secret,
            "subject_token_type=urn:t3:params:oauth:token-type:environment-bootstrap",
            "requested_token_type=urn:ietf:params:oauth:token-type:access_token",
        ].joined(separator: "&").utf8)
        let deadline = Date().addingTimeInterval(30)
        while isRunning, Date() < deadline {
            // Until it is ready, the server refuses connections and then answers 503.
            if let (data, response) = try? await URLSession.local.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let token = Self.field("access_token", in: data) {
                access = token
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw T3CLI.Failure("scrap chat couldn’t start its local T3 backend. Try again.")
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any]? = nil) async throws -> Data {
        var request = URLRequest(url: address.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "x-t3-orchestration-protocol")
        request.httpBody = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let (data, response) = try await URLSession.local.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else {
            throw T3CLI.Failure(Self.field("message", in: data) ?? "scrap chat’s local T3 backend refused a request.")
        }
        return data
    }

    func connect() async throws -> T3Connection {
        guard let ticket = Self.field("ticket", in: try await post("api/auth/websocket-ticket")) else {
            throw T3CLI.Failure("scrap chat couldn’t connect to its local T3 backend. Try again.")
        }
        return T3Connection(server: address, ticket: ticket)
    }

    /// Signs a web page in to this server.
    func cookies() async throws -> [HTTPCookie] {
        var request = URLRequest(url: address.appending(path: "api/auth/browser-session"))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["credential": secret])
        let (_, response) = try await URLSession.local.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let headers = response.allHeaderFields as? [String: String] else {
            throw T3CLI.Failure("scrap chat couldn’t open T3’s settings. Try again.")
        }
        return HTTPCookie.cookies(withResponseHeaderFields: headers, for: address)
    }

    private static func field(_ name: String, in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?[name] as? String
    }
}

extension URLSession {
    /// Keeps nothing on disk.
    static let local = URLSession(configuration: .ephemeral)
}
