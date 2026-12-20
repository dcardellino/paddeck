import Foundation
import Network

struct HTTPRequest: Sendable {
    var method: String
    /// The path without the query.
    var path: String
    /// Header names are lowercased.
    var headers: [String: String]
    var body: Data
    /// Query parameters, percent-decoded.
    var query: [String: String] = [:]

    /// The bearer token from an `Authorization` header.
    var bearerToken: String? {
        guard let value = headers["authorization"], value.lowercased().hasPrefix("bearer ") else { return nil }
        return String(value.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
    }

    var keepAlive: Bool { headers["connection"]?.lowercased().contains("close") != true }
}

struct HTTPResponse: Sendable {
    var status: Int
    var body: Data
    var contentType = "application/json"
    var headers: [String: String] = [:]

    static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, body: data)
    }

    static func text(_ text: String, status: Int) -> HTTPResponse {
        HTTPResponse(status: status, body: Data(text.utf8), contentType: "text/plain; charset=utf-8")
    }

    static func html(_ html: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: Data(html.utf8), contentType: "text/html; charset=utf-8",
                     headers: ["Cache-Control": "no-store", "Referrer-Policy": "no-referrer"])
    }

    static let reasons = [
        101: "Switching Protocols", 200: "OK", 204: "No Content", 304: "Not Modified", 400: "Bad Request",
        401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 410: "Gone",
        413: "Payload Too Large", 426: "Upgrade Required", 429: "Too Many Requests", 500: "Internal Server Error",
        503: "Service Unavailable",
    ]

    /// The status line, headers and body as sent on the wire.
    func serialized(keepAlive: Bool, includeBody: Bool = true) -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        if status != 304 && status != 204 {
            head += "Content-Type: \(contentType)\r\n"
        }
        head += "Content-Length: \(status == 304 || status == 204 ? 0 : body.count)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += keepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        if includeBody && status != 304 && status != 204 { data.append(body) }
        return data
    }
}

/// A minimal HTTP/1.1 server that listens on 127.0.0.1 only. One request per connection. Port 0 lets the system pick
/// a free port: `listeningPort` says which, once `onListening` reported success.
final class LocalHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest, @escaping @Sendable (HTTPResponse) -> Void) -> Void

    private let port: UInt16
    private let queue: DispatchQueue
    private let handler: Handler
    private var listener: NWListener?
    private let maxBodySize = 2 * 1024 * 1024
    /// Called on the queue once the server listens (nil), or when it can't (the error), such as when another process
    /// has the port. `start()` doesn't wait for either.
    var onListening: (@Sendable (Error?) -> Void)?
    private let portLock = NSLock()
    private var boundPort: UInt16?

    init(port: UInt16, queue: DispatchQueue, handler: @escaping Handler) {
        self.port = port
        self.queue = queue
        self.handler = handler
    }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                if let self, let port = listener?.port?.rawValue { self.portLock.withLock { self.boundPort = port } }
                self?.onListening?(nil)
            case .failed(let error):
                listener?.cancel()
                self?.onListening?(error)
            default:
                break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    /// The port it listens on, once listening.
    var listeningPort: UInt16? {
        portLock.withLock { boundPort }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
        // Requests that never complete are dropped; long-polling hooks answer well before this.
        queue.asyncAfter(deadline: .now() + 600) { connection.cancel() }
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch Self.parse(buffer, maxBodySize: self.maxBodySize) {
            case .complete(let request, _):
                self.handler(request) { response in
                    self.queue.async { self.respond(response, on: connection) }
                }
            case .invalid(let status):
                self.respond(.text("Bad request", status: status), on: connection)
            case .incomplete:
                if error != nil || isComplete {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func respond(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(keepAlive: false), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    enum ParseResult {
        case incomplete
        case invalid(status: Int)
        /// `consumed` is the number of bytes the request took from the buffer.
        case complete(HTTPRequest, consumed: Int)
    }

    static func parse(_ buffer: Data, maxBodySize: Int) -> ParseResult {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > 16 * 1024 ? .invalid(status: 400) : .incomplete
        }
        let head = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid(status: 400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .invalid(status: 400) }
        guard length <= maxBodySize else { return .invalid(status: 413) }
        let bodyStart = headerEnd.upperBound
        guard buffer.endIndex - bodyStart >= length else { return .incomplete }
        let target = String(requestLine[1])
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0])
        var query: [String: String] = [:]
        if parts.count > 1 {
            for item in parts[1].split(separator: "&") {
                let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(pair[0]).removingPercentEncoding ?? String(pair[0])
                let value = pair.count > 1
                    ? (String(pair[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
                query[name] = value
            }
        }
        let request = HTTPRequest(method: String(requestLine[0]), path: path, headers: headers,
                                  body: Data(buffer[bodyStart..<bodyStart + length]), query: query)
        return .complete(request, consumed: bodyStart + length - buffer.startIndex)
    }
}
