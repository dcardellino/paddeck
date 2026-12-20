import CryptoKit
import Foundation
import Security
import Testing
@testable import PadDeckAgentCore

@Suite("Web panel certificates")
struct WebCertificateTests {
    static func makeCA() throws -> (LocalCertificateAuthority, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-ca-\(UUID().uuidString)")
        let ca = try LocalCertificateAuthority(url: folder.appendingPathComponent("web-ca.json"), machineName: "Test Mac")
        return (ca, folder)
    }

    /// Evaluates `leaf` for `host` the way Safari does, with only the CA as anchor.
    static func evaluate(_ leaf: Data, host: String, anchor: Data) -> (ok: Bool, error: String) {
        let certificate = SecCertificateCreateWithData(nil, leaf as CFData)!
        let root = SecCertificateCreateWithData(nil, anchor as CFData)!
        var trust: SecTrust?
        SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, host as CFString), &trust)
        SecTrustSetAnchorCertificates(trust!, [root] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust!, true)
        var error: CFError?
        let ok = SecTrustEvaluateWithError(trust!, &error)
        return (ok, error.map { CFErrorCopyDescription($0) as String } ?? "")
    }

    @Test func serverCertificateIsTrustedForLocalNamesAndPrivateAddresses() throws {
        let (ca, folder) = try Self.makeCA()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (leaf, _) = try ca.issueServerCertificate(for: ["Test-Mac.local", "192.168.1.20", "127.0.0.1", "localhost",
                                                            "100.101.102.103", "fe80::1", "example.com", "8.8.8.8"])
        for host in ["test-mac.local", "192.168.1.20", "127.0.0.1", "localhost", "100.101.102.103"] {
            let result = Self.evaluate(leaf, host: host, anchor: ca.certificate)
            #expect(result.ok, "\(host): \(result.error)")
        }
        // Names outside the constraints were left out of the certificate.
        for host in ["other.local", "example.com", "8.8.8.8"] {
            #expect(Self.evaluate(leaf, host: host, anchor: ca.certificate).ok == false, "\(host)")
        }
    }

    @Test func nameConstraintsKeepTheCAOffOtherSites() throws {
        let (ca, folder) = try Self.makeCA()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A certificate for a public name, signed by the CA anyway (as a thief of its key could do).
        // The control case has the same structure and a permitted name, so a failure means the constraints worked.
        for (host, name, permitted) in [
            ("forged.local", DER.context(2, constructed: false, Array("forged.local".utf8)), true),
            ("10.1.2.3", DER.context(7, constructed: false, [10, 1, 2, 3]), true),
            ("example.com", DER.context(2, constructed: false, Array("example.com".utf8)), false),
            ("8.8.8.8", DER.context(7, constructed: false, [8, 8, 8, 8]), false),
        ] {
            let key = P256.Signing.PrivateKey()
            let leaf = try LocalCertificateAuthority.makeCertificate(
                subject: host, issuer: ca.commonName, publicKey: key.publicKey, signer: ca.key,
                notBefore: Date().addingTimeInterval(-60), notAfter: Date().addingTimeInterval(86_400),
                extensions: [
                    LocalCertificateAuthority.extensionField(OID.basicConstraints, critical: true, DER.sequence([])),
                    LocalCertificateAuthority.extensionField(OID.extendedKeyUsage, critical: false,
                                                             DER.sequence([DER.oid(OID.serverAuth)])),
                    LocalCertificateAuthority.extensionField(OID.subjectAltName, critical: false, DER.sequence([name])),
                ])
            let result = Self.evaluate(leaf, host: host, anchor: ca.certificate)
            #expect(result.ok == permitted, "\(host): \(result.error)")
        }
    }

    @Test func caIsSavedAndReloaded() throws {
        let (ca, folder) = try Self.makeCA()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("web-ca.json")
        let again = try LocalCertificateAuthority(url: url, machineName: "Renamed Mac")
        #expect(again.certificate == ca.certificate)
        #expect(again.commonName == "PadDeck CA (Test Mac)")
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect(ca.fingerprint.count == 32 * 3 - 1)
        #expect(ca.pem.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
    }

    @Test func serverIdentityAndProfile() throws {
        let (ca, folder) = try Self.makeCA()
        defer { try? FileManager.default.removeItem(at: folder) }
        let identity = try ca.serverIdentity(for: ["test-mac.local", "127.0.0.1"])
        var certificate: SecCertificate?
        #expect(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess)

        let profile = try PropertyListSerialization.propertyList(from: ca.profile(machineName: "Test Mac"), format: nil)
        let payloads = (profile as? [String: Any])?["PayloadContent"] as? [[String: Any]]
        #expect(payloads?.first?["PayloadType"] as? String == "com.apple.security.root")
        #expect(payloads?.first?["PayloadContent"] as? Data == ca.certificate)
    }
}
