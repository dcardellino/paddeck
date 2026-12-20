import Foundation

/// Frames are a 4-byte big-endian payload length followed by the payload.
public enum Framing {
    public static func encode(_ payload: Data) -> Data {
        var frame = Data(capacity: payload.count + 4)
        let length = UInt32(payload.count)
        frame.append(UInt8(truncatingIfNeeded: length >> 24))
        frame.append(UInt8(truncatingIfNeeded: length >> 16))
        frame.append(UInt8(truncatingIfNeeded: length >> 8))
        frame.append(UInt8(truncatingIfNeeded: length))
        frame.append(payload)
        return frame
    }
}

/// Reassembles frames from a byte stream that arrives in arbitrary chunks.
public struct FrameDecoder: Sendable {
    public enum DecodeError: Error, Equatable {
        case frameTooLarge(Int)
    }

    private var buffer = Data()
    public let maxFrameSize: Int

    public init(maxFrameSize: Int = PadDeck.maxFrameSize) {
        self.maxFrameSize = maxFrameSize
    }

    /// Adds received bytes and returns every frame that is now complete.
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var frames: [Data] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= 4 {
            let length = buffer[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= maxFrameSize else { throw DecodeError.frameTooLarge(length) }
            let payloadStart = offset + 4
            guard buffer.endIndex - payloadStart >= length else { break }
            frames.append(Data(buffer[payloadStart..<payloadStart + length]))
            offset = payloadStart + length
        }
        if offset > buffer.startIndex {
            buffer = Data(buffer[offset...])
        }
        return frames
    }
}

/// JSON coding used on the wire.
public enum Wire {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
