import Foundation

/// The live connection that T3 Code's own window uses to follow a chat.
@MainActor
final class T3Connection {
    private let socket: URLSessionWebSocketTask
    private var calls: [String: CheckedContinuation<Void, Error>] = [:]
    private(set) var isOpen = true
    /// Receives each change to the watched thread, as T3's event type and contents.
    var onEvent: ((String, [String: Any]) -> Void)?
    var onClose: (() -> Void)?

    init(server: URL, ticket: String) {
        var address = URLComponents(url: server.appending(path: "ws"), resolvingAgainstBaseURL: false)!
        address.scheme = "ws"
        address.queryItems = [.init(name: "orchestrationProtocol", value: T3Server.protocolVersion),
                              .init(name: "wsTicket", value: ticket)]
        socket = URLSession.shared.webSocketTask(with: address.url!)
        socket.maximumMessageSize = 64 << 20
        socket.resume()
        Task { [weak self, socket] in
            while let message = try? await socket.receive() {
                guard let self else { return }
                receive(message)
            }
            self?.close()
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        socket.cancel(with: .goingAway, reason: nil)
        let waiting = calls.values
        calls = [:]
        for call in waiting { call.resume(throwing: T3CLI.Failure("Quick Chat lost its connection to T3.")) }
        onClose?()
    }

    /// Returns once the server has answered. For a subscription, that is its first update.
    func call(_ method: String, _ payload: [String: Any]) async throws {
        guard isOpen else { throw T3CLI.Failure("Quick Chat lost its connection to T3.") }
        let id = UUID().uuidString
        try await withCheckedThrowingContinuation { continuation in
            calls[id] = continuation
            send(["_tag": "Request", "id": id, "tag": "orchestration." + method, "payload": payload, "headers": []])
        }
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
            if error != nil { Task { @MainActor in self?.close() } }
        }
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) {
        let data = switch message {
        case .string(let text): Data(text.utf8)
        case .data(let data): data
        @unknown default: Data()
        }
        let json = try? JSONSerialization.jsonObject(with: data)
        for reply in json as? [[String: Any]] ?? [json as? [String: Any] ?? [:]] {
            guard let id = reply["requestId"] as? String else { continue }
            switch reply["_tag"] as? String {
            case "Chunk":
                send(["_tag": "Ack", "requestId": id])
                calls.removeValue(forKey: id)?.resume()
                for item in reply["values"] as? [[String: Any]] ?? [] {
                    guard let event = item["event"] as? [String: Any], let type = event["type"] as? String else { continue }
                    onEvent?(type, event["payload"] as? [String: Any] ?? [:])
                }
            case "Exit":
                let exit = reply["exit"] as? [String: Any]
                if exit?["_tag"] as? String == "Success" {
                    calls.removeValue(forKey: id)?.resume()
                } else if let call = calls.removeValue(forKey: id) {
                    call.resume(throwing: T3CLI.Failure(Self.reason(in: exit)))
                } else {
                    // Updates stopped, so a reply could otherwise look unfinished forever.
                    close()
                }
            default: break
            }
        }
    }

    private static func reason(in exit: [String: Any]?) -> String {
        let cause = (exit?["cause"] as? [[String: Any]])?.first
        let error = cause?["error"] as? [String: Any]
        return error?["message"] as? String ?? cause?["defect"] as? String ?? "T3 couldn’t do that."
    }
}
