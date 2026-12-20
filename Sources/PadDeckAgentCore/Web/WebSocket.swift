import CryptoKit
import Foundation
import Network

/// RFC 6455 framing: the subset a browser client needs (text, ping/pong, close, fragmented messages).
enum WebSocketFrame {
    enum Opcode: UInt8 {
        case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
        var isControl: Bool { rawValue & 0x8 != 0 }
    }

    struct Frame: Equatable {
        var fin: Bool
        var opcode: Opcode
        var payload: Data
    }

    enum ParseError: Error, Equatable {
        case unmaskedClientFrame, reservedBits, unknownOpcode(UInt8), invalidControlFrame, tooLarge(Int)
    }

    /// Takes one frame off the front of `buffer`, or returns nil until the frame is complete.
    static func parse(_ buffer: inout Data, requireMask: Bool, maxPayload: Int) throws -> Frame? {
        let bytes = [UInt8](buffer.prefix(14))
        guard bytes.count >= 2 else { return nil }
        guard bytes[0] & 0x70 == 0 else { throw ParseError.reservedBits }
        guard let opcode = Opcode(rawValue: bytes[0] & 0x0F) else { throw ParseError.unknownOpcode(bytes[0] & 0x0F) }
        let fin = bytes[0] & 0x80 != 0
        let masked = bytes[1] & 0x80 != 0
        if requireMask && !masked { throw ParseError.unmaskedClientFrame }

        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = Int(bytes[2]) << 8 | Int(bytes[3])
            offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            var value: UInt64 = 0
            for byte in bytes[2..<10] { value = value << 8 | UInt64(byte) }
            guard value <= UInt64(maxPayload) else { throw ParseError.tooLarge(Int(clamping: value)) }
            length = Int(value)
            offset = 10
        }
        if opcode.isControl && (length > 125 || !fin) { throw ParseError.invalidControlFrame }
        guard length <= maxPayload else { throw ParseError.tooLarge(length) }

        var mask: [UInt8] = []
        if masked {
            guard bytes.count >= offset + 4 else { return nil }
            mask = Array(bytes[offset..<offset + 4])
            offset += 4
        }
        guard buffer.count >= offset + length else { return nil }
        let start = buffer.startIndex + offset
        var payload = [UInt8](buffer[start..<start + length])
        if masked {
            for index in payload.indices { payload[index] ^= mask[index & 3] }
        }
        buffer.removeFirst(offset + length)
        return Frame(fin: fin, opcode: opcode, payload: Data(payload))
    }

    static func encode(_ opcode: Opcode, payload: Data, fin: Bool = true, mask: [UInt8]? = nil) -> Data {
        var frame = Data([(fin ? 0x80 : 0) | opcode.rawValue])
        let maskBit: UInt8 = mask == nil ? 0 : 0x80
        switch payload.count {
        case ..<126:
            frame.append(maskBit | UInt8(payload.count))
        case ..<65_536:
            frame.append(maskBit | 126)
            frame.append(UInt8(payload.count >> 8))
            frame.append(UInt8(payload.count & 0xFF))
        default:
            frame.append(maskBit | 127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((payload.count >> shift) & 0xFF)) }
        }
        if let mask {
            frame.append(contentsOf: mask)
            frame.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset & 3] })
        } else {
            frame.append(payload)
        }
        return frame
    }

    /// `Sec-WebSocket-Accept` for a client's `Sec-WebSocket-Key`.
    static func acceptValue(for key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }
}

/// The server end of a WebSocket, after the HTTP upgrade. Use from the queue it was made on.
final class WebSocket: @unchecked Sendable {
    let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer: Data
    private var message = Data()
    private var messageOpcode: WebSocketFrame.Opcode?
    private var isClosed = false
    private var isClosing = false
    private let maxMessageSize: Int

    private(set) var lastReceived = Date()
    var onText: ((String) -> Void)?
    var onClose: ((String?) -> Void)?

    /// `buffer` holds bytes that arrived after the upgrade request.
    init(connection: NWConnection, queue: DispatchQueue, buffer: Data, maxMessageSize: Int = 1024 * 1024) {
        self.connection = connection
        self.queue = queue
        self.buffer = buffer
        self.maxMessageSize = maxMessageSize
    }

    /// Starts reading. Set the callbacks first.
    func start() {
        process()
        receive()
    }

    func send(text: String, completion: (@Sendable (Bool) -> Void)? = nil) {
        guard !isClosed, !isClosing else {
            completion?(false)
            return
        }
        let frame = WebSocketFrame.encode(.text, payload: Data(text.utf8))
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            completion?(error == nil)
            guard let self, let error else { return }
            self.queue.async { self.finish(reason: error.localizedDescription) }
        })
    }

    func close(code: UInt16 = 1000, reason: String = "") {
        guard !isClosed, !isClosing else { return }
        isClosing = true
        var payload = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
        payload.append(Data(reason.utf8.prefix(120)))
        connection.send(content: WebSocketFrame.encode(.close, payload: payload), completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.finish(reason: nil) }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.lastReceived = Date()
                self.process()
            }
            if let error {
                self.finish(reason: error.localizedDescription)
            } else if isComplete {
                self.finish(reason: "The browser closed the connection.")
            } else if !self.isClosed {
                self.receive()
            }
        }
    }

    private func process() {
        while !isClosed {
            let frame: WebSocketFrame.Frame?
            do {
                frame = try WebSocketFrame.parse(&buffer, requireMask: true, maxPayload: maxMessageSize)
            } catch {
                fail(code: 1002, reason: "Protocol error")
                return
            }
            guard let frame else { return }
            switch frame.opcode {
            case .ping:
                connection.send(content: WebSocketFrame.encode(.pong, payload: frame.payload), completion: .idempotent)
            case .pong:
                break
            case .close:
                close()
                return
            case .text, .binary:
                guard messageOpcode == nil else { return fail(code: 1002, reason: "Unfinished message") }
                if frame.fin {
                    deliver(frame.payload, opcode: frame.opcode)
                } else {
                    messageOpcode = frame.opcode
                    message = frame.payload
                }
            case .continuation:
                guard let opcode = messageOpcode else { return fail(code: 1002, reason: "Unexpected continuation") }
                message.append(frame.payload)
                guard message.count <= maxMessageSize else { return fail(code: 1009, reason: "Message too big") }
                if frame.fin {
                    let complete = message
                    message = Data()
                    messageOpcode = nil
                    deliver(complete, opcode: opcode)
                }
            }
        }
    }

    private func deliver(_ payload: Data, opcode: WebSocketFrame.Opcode) {
        guard opcode == .text, let text = String(data: payload, encoding: .utf8) else {
            return fail(code: 1003, reason: "Text only")
        }
        onText?(text)
    }

    private func fail(code: UInt16, reason: String) {
        close(code: code, reason: reason)
    }

    private func finish(reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        let callback = onClose
        onClose = nil
        onText = nil
        callback?(reason)
    }
}
