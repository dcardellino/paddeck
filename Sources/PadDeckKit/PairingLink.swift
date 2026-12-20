import Foundation

/// The content of the pairing QR code: `paddeck://pair?v=1&id=…&n=…&h=…&p=…&o=…&k=…&e=…`.
///
/// It carries a one-time 256-bit secret for the agent's pairing listener, so it must only be shown on the Mac's
/// screen (or copied to the user's own iPad).
public struct PairingLink: Sendable, Equatable {
    public var agentID: String
    public var agentName: String
    /// Addresses to try, in order: LAN or Tailscale IPs and the Mac's `.local` name.
    public var hosts: [String]
    /// Port of the pairing listener.
    public var port: UInt16
    /// PSK identity of this pairing offer.
    public var offerID: String
    public var secret: Data
    public var expires: Date?

    public init(agentID: String, agentName: String, hosts: [String], port: UInt16, offerID: String, secret: Data,
                expires: Date?) {
        self.agentID = agentID
        self.agentName = agentName
        self.hosts = hosts
        self.port = port
        self.offerID = offerID
        self.secret = secret
        self.expires = expires
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = PadDeck.urlScheme
        components.host = "pair"
        var items = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "id", value: agentID),
            URLQueryItem(name: "n", value: agentName),
            URLQueryItem(name: "h", value: hosts.joined(separator: ",")),
            URLQueryItem(name: "p", value: String(port)),
            URLQueryItem(name: "o", value: offerID),
            URLQueryItem(name: "k", value: secret.base64URLEncodedString()),
        ]
        if let expires {
            items.append(URLQueryItem(name: "e", value: String(Int(expires.timeIntervalSince1970))))
        }
        components.queryItems = items
        return components.url!
    }

    public enum ParseError: Error, Equatable {
        case notAPairingLink
        case unsupportedVersion
        case missingField(String)
        case invalidField(String)
        case noAllowedHost
    }

    /// Parses a link, tolerating surrounding whitespace. Only private, link-local, Tailscale and `.local` hosts are
    /// kept, so a link from elsewhere cannot point the iPad at a server on the internet.
    public init(string: String) throws {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == PadDeck.urlScheme,
              components.host?.lowercased() == "pair" else {
            throw ParseError.notAPairingLink
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] where query[item.name] == nil {
            query[item.name] = item.value
        }
        func field(_ name: String) throws -> String {
            guard let value = query[name], !value.isEmpty else { throw ParseError.missingField(name) }
            return value
        }

        guard try field("v") == "1" else { throw ParseError.unsupportedVersion }
        let agentID = try field("id")
        guard agentID.count <= 64 else { throw ParseError.invalidField("id") }
        let name = try field("n")
        guard name.count <= 100 else { throw ParseError.invalidField("n") }
        guard let port = UInt16(try field("p")), port > 0 else { throw ParseError.invalidField("p") }
        let offerID = try field("o")
        guard offerID.count <= 64, offerID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw ParseError.invalidField("o")
        }
        guard let secret = Data(base64URLEncoded: try field("k")), secret.count == PadDeck.keyLength else {
            throw ParseError.invalidField("k")
        }
        let hosts = try field("h").split(separator: ",").map(String.init).filter(Self.isAllowedHost)
        guard !hosts.isEmpty else { throw ParseError.noAllowedHost }

        var expires: Date?
        if let raw = query["e"] {
            guard let seconds = TimeInterval(raw) else { throw ParseError.invalidField("e") }
            expires = Date(timeIntervalSince1970: seconds)
        }

        self.init(agentID: agentID, agentName: name, hosts: Array(hosts.prefix(8)), port: port, offerID: offerID,
                  secret: secret, expires: expires)
    }

    /// Private IPv4 (10/8, 172.16/12, 192.168/16), link-local (169.254/16), Tailscale (100.64/10), loopback,
    /// IPv6 ULA (fc00::/7) and link-local (fe80::/10), and `.local` names.
    public static func isAllowedHost(_ host: String) -> Bool {
        let host = host.lowercased()
        guard !host.isEmpty, host.count <= 253 else { return false }
        if host.hasSuffix(".local") {
            return host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        if octets.count == 4, host.split(separator: ".", omittingEmptySubsequences: false).count == 4 {
            switch (octets[0], octets[1]) {
            case (10, _), (127, _): return true
            case (172, 16...31): return true
            case (192, 168): return true
            case (169, 254): return true
            case (100, 64...127): return true
            default: return false
            }
        }
        if host.contains(":"), host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "%" || $0.isLetter || $0.isNumber }) {
            return host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:") || host == "::1"
        }
        return false
    }
}
