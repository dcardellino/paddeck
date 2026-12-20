import Foundation

/// Constants shared by the iPad app and the Mac agent.
public enum PadDeck {
    /// Bumped when a message changes incompatibly.
    public static let protocolVersion = 1
    public static let bonjourServiceType = "_paddeck._tcp"
    public static let defaultPort: UInt16 = 47823
    /// Loopback-only HTTP port for Claude Code hooks.
    public static let defaultHookPort: UInt16 = 47824
    public static let urlScheme = "paddeck"
    public static let maxFrameSize = 4 * 1024 * 1024
    /// `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256`: PSK authentication with forward secrecy.
    public static let cipherSuite: UInt16 = 0xCCAC
    /// Length in bytes of pairing secrets and per-device keys.
    public static let keyLength = 32
    public static let pingInterval: TimeInterval = 5
    /// The iPad reconnects when it has heard nothing for this long.
    public static let clientSilenceTimeout: TimeInterval = 15
    /// The agent drops a session it has heard nothing from for this long.
    public static let agentSilenceTimeout: TimeInterval = 30
    public static let pairingLifetime: TimeInterval = 5 * 60
}

public extension Data {
    /// Cryptographically secure random bytes.
    static func random(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = generator.next() }
        return Data(bytes)
    }

    init?(base64URLEncoded string: String) {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        self.init(base64Encoded: base64)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A short random identifier, e.g. for PSK identities (`dev-k3j9…`).
public func randomIdentifier(prefix: String, length: Int = 12) -> String {
    let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
    var generator = SystemRandomNumberGenerator()
    let body = (0..<length).map { _ in alphabet[Int(generator.next(upperBound: UInt32(alphabet.count)))] }
    return prefix + String(body)
}
