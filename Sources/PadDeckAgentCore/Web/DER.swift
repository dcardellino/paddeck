import Foundation

/// The little DER (ASN.1) encoding needed to write X.509 certificates.
enum DER {
    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(_ items: [[UInt8]]) -> [UInt8] { tlv(0x30, items.flatMap { $0 }) }
    static func set(_ items: [[UInt8]]) -> [UInt8] { tlv(0x31, items.flatMap { $0 }) }
    static func boolean(_ value: Bool) -> [UInt8] { tlv(0x01, [value ? 0xFF : 0x00]) }
    static func utf8String(_ string: String) -> [UInt8] { tlv(0x0C, Array(string.utf8)) }
    static func octetString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x04, bytes) }

    static func bitString(_ bytes: [UInt8], unusedBits: UInt8 = 0) -> [UInt8] {
        tlv(0x03, [unusedBits] + bytes)
    }

    static func integer(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var remaining = value
        repeat {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        } while remaining > 0
        return unsignedInteger(bytes)
    }

    /// A non-negative integer given as big-endian bytes.
    static func unsignedInteger(_ bytes: [UInt8]) -> [UInt8] {
        var content = Array(bytes.drop { $0 == 0 })
        if content.isEmpty { content = [0] }
        if content[0] & 0x80 != 0 { content.insert(0, at: 0) }
        return tlv(0x02, content)
    }

    static func oid(_ components: [UInt]) -> [UInt8] {
        precondition(components.count >= 2)
        var content: [UInt8] = [UInt8(components[0] * 40 + components[1])]
        for component in components.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(component & 0x7F)]
            var value = component >> 7
            while value > 0 {
                chunk.insert(UInt8(value & 0x7F) | 0x80, at: 0)
                value >>= 7
            }
            content += chunk
        }
        return tlv(0x06, content)
    }

    /// UTCTime before 2050, GeneralizedTime from then on (RFC 5280, 4.1.2.5).
    static func time(_ date: Date) -> [UInt8] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year ?? 2000
        let rest = [parts.month, parts.day, parts.hour, parts.minute, parts.second]
            .map { String(format: "%02d", $0 ?? 0) }.joined()
        if year < 2050 {
            return tlv(0x17, Array((String(format: "%02d", year % 100) + rest + "Z").utf8))
        }
        return tlv(0x18, Array((String(format: "%04d", year) + rest + "Z").utf8))
    }

    /// A context-specific tag: `constructed` for explicit tags and implicit SEQUENCEs, primitive otherwise.
    static func context(_ number: UInt8, constructed: Bool, _ content: [UInt8]) -> [UInt8] {
        tlv((constructed ? 0xA0 : 0x80) | number, content)
    }
}

/// Object identifiers used in the certificates.
enum OID {
    static let ecdsaWithSHA256: [UInt] = [1, 2, 840, 10045, 4, 3, 2]
    static let ecPublicKey: [UInt] = [1, 2, 840, 10045, 2, 1]
    static let prime256v1: [UInt] = [1, 2, 840, 10045, 3, 1, 7]
    static let commonName: [UInt] = [2, 5, 4, 3]
    static let organizationName: [UInt] = [2, 5, 4, 10]
    static let subjectKeyIdentifier: [UInt] = [2, 5, 29, 14]
    static let keyUsage: [UInt] = [2, 5, 29, 15]
    static let subjectAltName: [UInt] = [2, 5, 29, 17]
    static let basicConstraints: [UInt] = [2, 5, 29, 19]
    static let nameConstraints: [UInt] = [2, 5, 29, 30]
    static let authorityKeyIdentifier: [UInt] = [2, 5, 29, 35]
    static let extendedKeyUsage: [UInt] = [2, 5, 29, 37]
    static let serverAuth: [UInt] = [1, 3, 6, 1, 5, 5, 7, 3, 1]
}
