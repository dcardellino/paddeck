import CryptoKit
import Darwin
import Foundation
import PadDeckKit
import Security

/// The agent's own certificate authority for the web panel.
///
/// The iPad trusts this CA once, through a profile from the setup page. The agent then issues itself server certificates
/// for its current addresses. A critical name-constraints extension limits the CA to `.local` names, `localhost` and
/// private, link-local, Tailscale and loopback IPv4 addresses, so trusting it can't be abused for other sites, even if
/// its key leaked. Keys stay in memory and in the agent's folder; nothing goes into the Keychain.
public final class LocalCertificateAuthority: @unchecked Sendable {
    public enum CertificateError: Error, LocalizedError {
        case invalidCertificate
        case keyImportFailed(String)
        case identityFailed

        public var errorDescription: String? {
            switch self {
            case .invalidCertificate: "The certificate could not be created."
            case .keyImportFailed(let detail): "The certificate key could not be loaded: \(detail)"
            case .identityFailed: "The server identity could not be created."
            }
        }
    }

    private struct Stored: Codable {
        var version = 1
        var key: Data
        var certificate: Data
    }

    /// DER encoding of the CA certificate, as installed on the iPad.
    public let certificate: Data
    public let commonName: String
    let key: P256.Signing.PrivateKey

    /// Server certificates last 397 days, inside the 398 days Apple platforms accept.
    static let serverLifetime: TimeInterval = 397 * 86_400

    /// Loads the CA from `url`, or creates and saves one.
    public init(url: URL, machineName: String) throws {
        if let data = try? Data(contentsOf: url),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: stored.key),
           SecCertificateCreateWithData(nil, stored.certificate as CFData) != nil {
            self.key = key
            self.certificate = stored.certificate
            self.commonName = (SecCertificateCopySubjectSummary(
                SecCertificateCreateWithData(nil, stored.certificate as CFData)!) as String?) ?? "PadDeck"
            return
        }
        let key = P256.Signing.PrivateKey()
        let commonName = "PadDeck CA (\(machineName))"
        let now = Date()
        let certificate = try Self.makeCertificate(
            subject: commonName, issuer: commonName, publicKey: key.publicKey, signer: key,
            notBefore: now.addingTimeInterval(-86_400), notAfter: now.addingTimeInterval(20 * 365 * 86_400),
            extensions: [
                Self.extensionField(OID.basicConstraints, critical: true,
                                    DER.sequence([DER.boolean(true), DER.integer(0)])),
                // keyCertSign and cRLSign.
                Self.extensionField(OID.keyUsage, critical: true, DER.bitString([0x06], unusedBits: 1)),
                Self.extensionField(OID.subjectKeyIdentifier, critical: false,
                                    DER.octetString(Self.keyIdentifier(key.publicKey))),
                Self.extensionField(OID.nameConstraints, critical: true, Self.permittedNames),
            ])
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(Stored(key: key.rawRepresentation, certificate: certificate))
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        self.key = key
        self.certificate = certificate
        self.commonName = commonName
    }

    /// SHA-256 of the CA certificate, e.g. `3F:A2:…`, as iOS shows it under the profile's details.
    public var fingerprint: String {
        SHA256.hash(data: certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// The first 8 bytes of the fingerprint in groups of four, for comparing at a glance.
    public var shortFingerprint: String {
        let hex = SHA256.hash(data: certificate).prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { offset -> String in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 4)])
        }.joined(separator: " ")
    }

    /// PEM of the CA certificate, e.g. for `simctl keychain add-root-cert`.
    public var pem: String {
        let base64 = certificate.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(base64)\n-----END CERTIFICATE-----\n"
    }

    // MARK: Server certificates

    /// A certificate for these host names and IPv4 addresses, signed by the CA, with its private key.
    /// Hosts outside the CA's name constraints (and IPv6 addresses) are left out.
    func issueServerCertificate(for hosts: [String], now: Date = Date()) throws -> (certificate: Data, key: P256.Signing.PrivateKey) {
        let serverKey = P256.Signing.PrivateKey()
        var names: [[UInt8]] = []
        var seen = Set<String>()
        for host in hosts {
            let lowered = host.lowercased()
            guard seen.insert(lowered).inserted else { continue }
            if let address = Self.ipv4Bytes(lowered) {
                if Self.isPermitted(ipv4: address) { names.append(DER.context(7, constructed: false, address)) }
            } else if Self.isPermitted(dnsName: lowered) {
                names.append(DER.context(2, constructed: false, Array(lowered.utf8)))
            }
        }
        let certificate = try Self.makeCertificate(
            subject: hosts.first ?? "PadDeck", issuer: commonName, publicKey: serverKey.publicKey, signer: key,
            notBefore: now.addingTimeInterval(-86_400), notAfter: now.addingTimeInterval(Self.serverLifetime),
            extensions: [
                Self.extensionField(OID.basicConstraints, critical: true, DER.sequence([])),
                // digitalSignature.
                Self.extensionField(OID.keyUsage, critical: true, DER.bitString([0x80], unusedBits: 7)),
                Self.extensionField(OID.extendedKeyUsage, critical: false, DER.sequence([DER.oid(OID.serverAuth)])),
                Self.extensionField(OID.subjectAltName, critical: false, DER.sequence(names)),
                Self.extensionField(OID.subjectKeyIdentifier, critical: false,
                                    DER.octetString(Self.keyIdentifier(serverKey.publicKey))),
                Self.extensionField(OID.authorityKeyIdentifier, critical: false,
                                    DER.sequence([DER.context(0, constructed: false, Self.keyIdentifier(key.publicKey))])),
            ])
        return (certificate, serverKey)
    }

    /// A TLS server identity for these hosts.
    func serverIdentity(for hosts: [String]) throws -> SecIdentity {
        let (der, serverKey) = try issueServerCertificate(for: hosts)
        return try Self.identity(certificate: der, key: serverKey)
    }

    static func identity(certificate der: Data, key: P256.Signing.PrivateKey) throws -> SecIdentity {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw CertificateError.invalidCertificate
        }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, &error) else {
            let detail = error.map { $0.takeRetainedValue().localizedDescription } ?? "unknown error"
            throw CertificateError.keyImportFailed(detail)
        }
        guard let identity = SecIdentityCreate(nil, certificate, secKey) else { throw CertificateError.identityFailed }
        return identity
    }

    // MARK: iOS profile

    /// A configuration profile that installs the CA on an iPad. iOS then asks to turn on full trust for it in
    /// Settings › General › About › Certificate Trust Settings.
    public func profile(machineName: String) -> Data {
        let digest = Array(SHA256.hash(data: certificate))
        let payloadUUID = Self.uuid(from: digest, salt: 1)
        let profileUUID = Self.uuid(from: digest, salt: 2)
        let suffix = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        let certificatePayload: [String: Any] = [
            "PayloadCertificateFileName": "PadDeck.cer",
            "PayloadContent": certificate,
            "PayloadDescription": "Lets this device open the PadDeck panel served by \(machineName).",
            "PayloadDisplayName": commonName,
            "PayloadIdentifier": "local.paddeck.ca.\(suffix)",
            "PayloadType": "com.apple.security.root",
            "PayloadUUID": payloadUUID,
            "PayloadVersion": 1,
        ]
        let profile: [String: Any] = [
            "PayloadContent": [certificatePayload],
            "PayloadDescription": "Installs the certificate of the PadDeck agent on \(machineName). It can only be "
                + "used for local network addresses.",
            "PayloadDisplayName": "PadDeck – \(machineName)",
            "PayloadIdentifier": "local.paddeck.profile.\(suffix)",
            "PayloadRemovalDisallowed": false,
            "PayloadType": "Configuration",
            "PayloadUUID": profileUUID,
            "PayloadVersion": 1,
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)) ?? Data()
    }

    // MARK: Building blocks

    static func makeCertificate(subject: String, issuer: String, publicKey: P256.Signing.PublicKey,
                                signer: P256.Signing.PrivateKey, notBefore: Date, notAfter: Date,
                                extensions: [[UInt8]]) throws -> Data {
        let algorithm = DER.sequence([DER.oid(OID.ecdsaWithSHA256)])
        var serial = Array(Data.random(count: 16))
        serial[0] = (serial[0] & 0x7F) | 0x01
        let tbs = DER.sequence([
            DER.context(0, constructed: true, DER.integer(2)),
            DER.unsignedInteger(serial),
            algorithm,
            name(issuer),
            DER.sequence([DER.time(notBefore), DER.time(notAfter)]),
            name(subject),
            DER.sequence([
                DER.sequence([DER.oid(OID.ecPublicKey), DER.oid(OID.prime256v1)]),
                DER.bitString(Array(publicKey.x963Representation)),
            ]),
            DER.context(3, constructed: true, DER.sequence(extensions)),
        ])
        let signature = try signer.signature(for: Data(tbs)).derRepresentation
        let der = Data(DER.sequence([tbs, algorithm, DER.bitString(Array(signature))]))
        guard SecCertificateCreateWithData(nil, der as CFData) != nil else { throw CertificateError.invalidCertificate }
        return der
    }

    private static func name(_ commonName: String) -> [UInt8] {
        DER.sequence([
            DER.set([DER.sequence([DER.oid(OID.organizationName), DER.utf8String("PadDeck")])]),
            DER.set([DER.sequence([DER.oid(OID.commonName), DER.utf8String(commonName)])]),
        ])
    }

    static func extensionField(_ oid: [UInt], critical: Bool, _ value: [UInt8]) -> [UInt8] {
        DER.sequence([DER.oid(oid)] + (critical ? [DER.boolean(true)] : []) + [DER.octetString(value)])
    }

    /// RFC 5280's method 1: SHA-1 of the public key bits. (An identifier, not a security measure.)
    static func keyIdentifier(_ key: P256.Signing.PublicKey) -> [UInt8] {
        Array(Insecure.SHA1.hash(data: key.x963Representation))
    }

    /// The IPv4 ranges the CA may vouch for, as (network, mask).
    static let permittedIPv4: [([UInt8], [UInt8])] = [
        ([10, 0, 0, 0], [255, 0, 0, 0]),
        ([172, 16, 0, 0], [255, 240, 0, 0]),
        ([192, 168, 0, 0], [255, 255, 0, 0]),
        ([169, 254, 0, 0], [255, 255, 0, 0]),
        ([100, 64, 0, 0], [255, 192, 0, 0]), // Tailscale (CGNAT range)
        ([127, 0, 0, 0], [255, 0, 0, 0]),
    ]

    /// NameConstraints with only permitted subtrees: the DNS names `local` (which covers every `*.local` name)
    /// and `localhost`, and the IPv4 ranges above.
    private static var permittedNames: [UInt8] {
        var subtrees: [[UInt8]] = [
            DER.sequence([DER.context(2, constructed: false, Array("local".utf8))]),
            DER.sequence([DER.context(2, constructed: false, Array("localhost".utf8))]),
        ]
        for (network, mask) in permittedIPv4 {
            subtrees.append(DER.sequence([DER.context(7, constructed: false, network + mask)]))
        }
        return DER.sequence([DER.context(0, constructed: true, subtrees.flatMap { $0 })])
    }

    static func isPermitted(ipv4 address: [UInt8]) -> Bool {
        permittedIPv4.contains { network, mask in
            zip(address, zip(network, mask)).allSatisfy { byte, pair in byte & pair.1 == pair.0 }
        }
    }

    static func isPermitted(dnsName name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count < 254, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") })
        else { return false }
        return name == "localhost" || (name.hasSuffix(".local") && name.count > ".local".count)
    }

    static func ipv4Bytes(_ string: String) -> [UInt8]? {
        var address = in_addr()
        guard inet_pton(AF_INET, string, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address.s_addr) { Array($0) }
    }

    private static func uuid(from digest: [UInt8], salt: UInt8) -> String {
        var bytes = Array(digest.prefix(16))
        bytes[0] ^= salt
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return uuid.uuidString
    }
}
