import Foundation
import Network
import Testing
@testable import HarborCore

/// Loopback server that answers every request with a fixed status line and headers, and counts requests per path.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var paths: [String] = []
    private let respond: @Sendable (String) -> String

    init(respond: @escaping @Sendable (String) -> String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.respond = respond
    }

    var requestedPaths: [String] { lock.withLock { paths } }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                lock.withLock { paths.append(path) }
                connection.send(content: Data(respond(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    func stop() { listener.cancel() }
}

@Suite struct RedirectTests {
    /// /v1/days and /v1/pair redirect to /elsewhere, which would answer 200 if it were ever followed.
    func redirecting(_ status: Int) throws -> LoopbackServer {
        try LoopbackServer { path in
            if path == "/elsewhere" {
                return "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
            }
            return "HTTP/1.1 \(status) Moved\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
    }

    @Test(arguments: ["/v1/days", "/v1/pair"], [301, 302, 307, 308])
    func redirectIsAFailedSendAndIsNotFollowed(path: String, status: Int) async throws {
        let server = try redirecting(status)
        let base = try await server.start()
        defer { server.stop() }

        await #expect(throws: TransportError.self) {
            _ = try await ReceiverHTTP().post(base, path: path, body: Data("{}".utf8), headers: [:])
        }
        #expect(server.requestedPaths == [path])
    }

    @Test func plainSuccessStillWorks() async throws {
        let server = try LoopbackServer { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}" }
        let base = try await server.start()
        defer { server.stop() }
        let data = try await ReceiverHTTP().post(base, path: "/v1/days", body: Data("{}".utf8), headers: [:])
        #expect(data == Data("{}".utf8))
    }
}
