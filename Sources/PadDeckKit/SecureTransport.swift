import Foundation
import Network
import Security

/// A TLS pre-shared key and the identity that names it.
public struct PreSharedKey: Sendable, Hashable {
    public var identity: String
    public var key: Data

    public init(identity: String, key: Data) {
        self.identity = identity
        self.key = key
    }
}

/// Network parameters for PadDeck connections: TLS 1.2 with ECDHE-PSK and ChaCha20-Poly1305 over TCP.
///
/// Both ends authenticate with the pre-shared key; ECDHE adds forward secrecy. A listener may hold several keys and
/// accepts any of them; it cannot tell which one a client used, which is why pairing runs on its own listener.
public enum SecureTransport {
    public static func parameters(keys: [PreSharedKey]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        for psk in keys {
            sec_protocol_options_add_pre_shared_key(options, psk.key.dispatchData, Data(psk.identity.utf8).dispatchData)
        }
        if let suite = tls_ciphersuite_t(rawValue: PadDeck.cipherSuite) {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 6

        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }

    /// True when the connection negotiated the ECDHE suite. Anything else lacks forward secrecy and is closed.
    public static func usesExpectedCipherSuite(_ connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return false
        }
        let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata)
        return suite.rawValue == PadDeck.cipherSuite
    }
}

extension Data {
    var dispatchData: __DispatchData {
        withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }
}
