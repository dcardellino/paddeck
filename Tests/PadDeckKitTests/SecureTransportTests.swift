import Foundation
import Network
import Testing
@testable import PadDeckKit

/// Real TLS-PSK connections over loopback.
@Suite("Secure transport", .serialized)
struct SecureTransportTests {
    typealias AgentSide = PeerConnection<ClientMessage, AgentMessage>
    typealias ClientSide = PeerConnection<AgentMessage, ClientMessage>

    let keys = [
        PreSharedKey(identity: "dev-a", key: Data.random(count: 32)),
        PreSharedKey(identity: "dev-b", key: Data.random(count: 32)),
    ]

    /// Starts an echo-style server: answers every ping with a pong.
    func startServer(queue: DispatchQueue) async throws -> (NWListener, NWEndpoint.Port) {
        let parameters = SecureTransport.parameters(keys: keys)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            let peer = AgentSide(connection: connection, queue: queue)
            peer.start { event in
                if case .message(.ping(let value)) = event { peer.send(.pong(value)) }
            }
        }
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            let resumed = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if resumed.set() { continuation.resume(returning: listener.port!) }
                case .failed(let error): if resumed.set() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return (listener, port)
    }

    /// Connects with `key`, sends a ping and reports the outcome.
    func ping(port: NWEndpoint.Port, key: PreSharedKey, queue: DispatchQueue) async -> String {
        let connection = NWConnection(host: "127.0.0.1", port: port, using: SecureTransport.parameters(keys: [key]))
        let client = ClientSide(connection: connection, queue: queue)
        return await withCheckedContinuation { continuation in
            let resumed = OnceFlag()
            client.start { event in
                switch event {
                case .ready: client.send(.ping(99))
                case .message(.pong(let value)):
                    if resumed.set() { continuation.resume(returning: "pong \(value)") }
                    client.close()
                case .message: break
                case .closed(let reason):
                    if resumed.set() { continuation.resume(returning: "closed: \(reason ?? "clean")") }
                }
            }
        }
    }

    @Test func pairedKeysConnectAndExchangeMessages() async throws {
        let queue = DispatchQueue(label: "test.transport")
        let (listener, port) = try await startServer(queue: queue)
        defer { listener.cancel() }
        #expect(await ping(port: port, key: keys[0], queue: queue) == "pong 99")
        #expect(await ping(port: port, key: keys[1], queue: queue) == "pong 99")
    }

    @Test func wrongKeysAndUnknownIdentitiesAreRefused() async throws {
        let queue = DispatchQueue(label: "test.transport.refuse")
        let (listener, port) = try await startServer(queue: queue)
        defer { listener.cancel() }
        let wrongKey = PreSharedKey(identity: "dev-a", key: Data.random(count: 32))
        let unknown = PreSharedKey(identity: "dev-z", key: keys[0].key)
        #expect(await ping(port: port, key: wrongKey, queue: queue).hasPrefix("closed"))
        #expect(await ping(port: port, key: unknown, queue: queue).hasPrefix("closed"))
    }
}

/// Lets exactly one caller through, from any thread.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func set() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
