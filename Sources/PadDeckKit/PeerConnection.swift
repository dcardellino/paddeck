import Foundation
import Network

/// A framed, JSON-coded message connection over an `NWConnection`. Used by both ends.
///
/// All state lives on `queue`; `send` and `close` may be called from any thread. Events are delivered on `queue`.
public final class PeerConnection<Incoming: Decodable & Sendable, Outgoing: Encodable & Sendable>: @unchecked Sendable {
    public enum Event: Sendable {
        case ready
        case message(Incoming)
        /// The connection ended. `reason` is nil for a clean close.
        case closed(reason: String?)
    }

    public let connection: NWConnection
    public let queue: DispatchQueue
    private var decoder = FrameDecoder()
    private let jsonEncoder = Wire.makeEncoder()
    private let jsonDecoder = Wire.makeDecoder()
    private var handler: (@Sendable (Event) -> Void)?
    private var isClosed = false
    private var isReady = false
    /// When data last arrived. Read on `queue`.
    public private(set) var lastReceived = Date()

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public var endpointDescription: String { connection.endpoint.debugDescription }

    public func start(_ handler: @escaping @Sendable (Event) -> Void) {
        self.handler = handler
        connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
        connection.start(queue: queue)
    }

    public func send(_ message: Outgoing, completion: (@Sendable (Bool) -> Void)? = nil) {
        queue.async { [self] in
            guard !isClosed, let payload = try? jsonEncoder.encode(message) else {
                completion?(false)
                return
            }
            connection.send(content: Framing.encode(payload), completion: .contentProcessed { [weak self] error in
                if let error { self?.finish(reason: error.localizedDescription) }
                completion?(error == nil)
            })
        }
    }

    public func close() {
        queue.async { [self] in finish(reason: nil) }
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard SecureTransport.usesExpectedCipherSuite(connection) else {
                finish(reason: "The connection did not negotiate the expected cipher suite.")
                return
            }
            isReady = true
            lastReceived = Date()
            handler?(.ready)
            receive()
        case .waiting(let error):
            // A client should try another address instead of waiting for this one.
            finish(reason: Self.describe(error))
        case .failed(let error):
            finish(reason: Self.describe(error))
        case .cancelled:
            finish(reason: nil)
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.lastReceived = Date()
                do {
                    for frame in try self.decoder.append(data) {
                        // An unknown or newer message is skipped, not fatal.
                        if let message = try? self.jsonDecoder.decode(Incoming.self, from: frame) {
                            self.handler?(.message(message))
                            if self.isClosed { return }
                        }
                    }
                } catch {
                    self.finish(reason: "Received an oversized frame.")
                    return
                }
            }
            if let error {
                self.finish(reason: Self.describe(error))
            } else if isComplete {
                self.finish(reason: "The other side closed the connection.")
            } else {
                self.receive()
            }
        }
    }

    private func finish(reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let handler = self.handler
        self.handler = nil
        handler?(.closed(reason: reason))
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .tls(let status):
            switch status {
            case -9820, -9864: return "The Mac did not accept this iPad's key (TLS \(status)). Pair again."
            default: return "Secure connection failed (TLS \(status))."
            }
        case .posix(let code) where code == .ECONNREFUSED:
            return "Connection refused. Is the PadDeck agent running?"
        case .posix(let code) where code == .ETIMEDOUT:
            return "Timed out."
        default:
            return error.localizedDescription
        }
    }
}
