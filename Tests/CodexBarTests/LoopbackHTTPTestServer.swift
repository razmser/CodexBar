#if os(macOS)
import Foundation
import Network
@testable import CodexBarCore

final class LoopbackHTTPTestServer: @unchecked Sendable {
    let requests = LockIsolated<[String]>([])
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackHTTPTestServer")
    let connections = LockIsolated(0)
    private let respond: @Sendable (UInt16, String) -> String

    init(respond: @escaping @Sendable (UInt16, String) -> String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        self.listener = try NWListener(using: parameters)
        self.respond = respond
    }

    func start() async throws -> UInt16 {
        self.listener.newConnectionHandler = { [self] connection in
            self.connections.setValue(self.connections.value + 1)
            let port = self.listener.port!.rawValue
            LoopbackHTTPTestConnection(
                connection: connection,
                requests: self.requests,
                respond: { self.respond(port, $0) }).start(queue: self.queue)
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.listener.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: self.listener.port!.rawValue)
                case let .failed(error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            self.listener.start(queue: self.queue)
        }
    }

    func stop() { self.listener.cancel() }
}

private final class LoopbackHTTPTestConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let requests: LockIsolated<[String]>
    private let respond: @Sendable (String) -> String
    private var buffer = Data()

    init(connection: NWConnection, requests: LockIsolated<[String]>, respond: @escaping @Sendable (String) -> String) {
        self.connection = connection
        self.requests = requests
        self.respond = respond
    }

    func start(queue: DispatchQueue) {
        self.connection.start(queue: queue)
        self.receive()
    }

    private func receive() {
        self.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] data, _, complete, error in
            if let data { self.buffer.append(data) }
            guard error == nil, self.buffer.count <= 8192 else { self.connection.cancel(); return }
            guard let request = String(data: self.buffer, encoding: .utf8) else {
                self.connection.cancel()
                return
            }
            guard request.contains("\r\n\r\n") else {
                if complete { self.connection.cancel() } else { self.receive() }
                return
            }
            self.requests.setValue(self.requests.value + [request])
            let reply = self.respond(request)
            self.connection.send(content: Data(reply.utf8), completion: .contentProcessed { [connection] _ in
                connection.cancel()
            })
        }
    }
}
#endif
