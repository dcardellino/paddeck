import Foundation
import Network
import Security

/// HTTP/1.1 with keep-alive and WebSocket upgrades, over TLS or plain TCP. Serves the web panel and its setup page.
///
/// Everything, the handler included, runs on `queue`.
final class WebServer: @unchecked Sendable {
    enum Reply {
        case response(HTTPResponse)
        /// Accept a WebSocket upgrade; the closure gets the open socket.
        case webSocket((WebSocket) -> Void)
    }

    typealias Handler = (HTTPRequest) -> Reply

    let port: UInt16
    private let identity: SecIdentity?
    private let queue: DispatchQueue
    private let handler: Handler
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    static let maxConnections = 64

    var onStateChange: ((NWListener.State) -> Void)?

    /// With an `identity`, the server speaks TLS (1.2 or later).
    init(port: UInt16, identity: SecIdentity?, queue: DispatchQueue, handler: @escaping Handler) {
        self.port = port
        self.identity = identity
        self.queue = queue
        self.handler = handler
    }

    func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        let parameters: NWParameters
        if let identity, let secIdentity = sec_identity_create(identity) {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            parameters = NWParameters(tls: tls, tcp: tcp)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcp)
        }
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in self?.onStateChange?(state) }
        self.listener = listener
        listener.start(queue: queue)
    }

    /// The port actually bound (useful when started on port 0).
    var boundPort: UInt16? { listener?.port?.rawValue }

    func stop(closingConnections: Bool = true) {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        if closingConnections {
            for connection in connections.values { connection.close() }
            connections.removeAll()
        }
    }

    private func accept(_ nwConnection: NWConnection) {
        guard connections.count < Self.maxConnections else {
            nwConnection.cancel()
            return
        }
        let connection = HTTPConnection(connection: nwConnection, queue: queue, handler: handler)
        let key = ObjectIdentifier(connection)
        connection.onFinish = { [weak self] in self?.connections[key] = nil }
        connections[key] = connection
        connection.start()
    }
}

/// One HTTP connection: requests in order, until it closes or becomes a WebSocket.
private final class HTTPConnection: @unchecked Sendable {
    let connection: NWConnection
    private let queue: DispatchQueue
    private let handler: WebServer.Handler
    private var buffer = Data()
    private var lastActivity = Date()
    private var finished = false
    /// A response with `Connection: close` is on its way; read nothing more.
    private var closing = false
    var onFinish: (() -> Void)?

    static let idleTimeout: TimeInterval = 75
    static let maxBodySize = 64 * 1024

    init(connection: NWConnection, queue: DispatchQueue, handler: @escaping WebServer.Handler) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish(cancel: false)
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        scheduleIdleCheck()
    }

    func close() {
        finish(cancel: true)
    }

    private func scheduleIdleCheck() {
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.finished else { return }
            if Date().timeIntervalSince(self.lastActivity) > Self.idleTimeout {
                self.finish(cancel: true)
            } else {
                self.scheduleIdleCheck()
            }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.lastActivity = Date()
            }
            let upgraded = self.processRequests()
            if upgraded || self.finished || self.closing { return }
            if error != nil || isComplete {
                self.finish(cancel: true)
            } else {
                self.receive()
            }
        }
    }

    /// Handles every complete request in the buffer. Returns true when the connection became a WebSocket.
    private func processRequests() -> Bool {
        while !finished && !closing {
            switch LocalHTTPServer.parse(buffer, maxBodySize: Self.maxBodySize) {
            case .incomplete:
                return false
            case .invalid(let status):
                send(.text("Bad request", status: status), keepAlive: false, isHead: false)
                return false
            case .complete(let request, let consumed):
                buffer.removeFirst(consumed)
                switch handler(request) {
                case .response(let response):
                    send(response, keepAlive: request.keepAlive, isHead: request.method == "HEAD")
                case .webSocket(let accept):
                    upgrade(request, accept: accept)
                    return true
                }
            }
        }
        return false
    }

    private func upgrade(_ request: HTTPRequest, accept: (WebSocket) -> Void) {
        guard request.method == "GET",
              request.headers["upgrade"]?.lowercased() == "websocket",
              request.headers["connection"]?.lowercased().contains("upgrade") == true,
              request.headers["sec-websocket-version"] == "13",
              let key = request.headers["sec-websocket-key"], Data(base64Encoded: key)?.count == 16 else {
            send(.text("Expected a WebSocket upgrade", status: 426), keepAlive: false, isHead: false)
            return
        }
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketFrame.acceptValue(for: key))\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .idempotent)
        // The WebSocket owns the connection from here on.
        finished = true
        connection.stateUpdateHandler = nil
        let socket = WebSocket(connection: connection, queue: queue, buffer: buffer)
        buffer = Data()
        onFinish?()
        onFinish = nil
        accept(socket)
    }

    private func send(_ response: HTTPResponse, keepAlive: Bool, isHead: Bool) {
        let data = response.serialized(keepAlive: keepAlive, includeBody: !isHead)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            guard !keepAlive, let self else { return }
            self.queue.async { self.finish(cancel: true) }
        })
        if !keepAlive {
            closing = true
            buffer = Data()
        }
    }

    private func finish(cancel: Bool) {
        guard !finished else { return }
        finished = true
        if cancel { connection.cancel() }
        onFinish?()
        onFinish = nil
    }
}
