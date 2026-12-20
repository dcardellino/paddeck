import Foundation
import Network
import PadDeckKit
import Security
import UIKit

/// The Mac this iPad is paired with. The device key is not stored here but in the Keychain.
struct PairedMac: Codable, Equatable {
    var agentID: String
    var name: String
    /// This iPad's PSK identity on that Mac.
    var deviceID: String
    var hosts: [String]
    var port: UInt16
    var pairedAt: Date
    /// The address that last worked, tried first on the next launch.
    var lastHost: String?
}

/// Device keys in the Keychain: this device only, readable after the first unlock (the panel runs unattended).
enum Keychain {
    private static let service = "PadDeck device key"

    static func save(_ key: Data, account: String) throws {
        delete(account: account)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: key,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't save the key in the Keychain (\(status))."])
        }
    }

    static func load(account: String) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func delete(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Facts about this iPad that the Mac shows in its device list.
enum DeviceInfo {
    static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    @MainActor static var systemVersion: String { UIDevice.current.systemVersion }

    @MainActor static var defaultName: String { UIDevice.current.name }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }
}

enum PairingError: LocalizedError {
    case expired
    case rejected(String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .expired: "This pairing code has expired. Make a new one on the Mac."
        case .rejected(let reason): reason
        case .unreachable(let detail):
            "Couldn't reach the Mac (\(detail)). Check that the iPad is on the same network. If the agent runs in a "
                + "terminal, allow that terminal app under Privacy & Security › Local Network in the Mac's settings."
        }
    }
}

/// Runs the pairing exchange against the Mac's pairing listener, trying each address in the link.
enum PairingClient {
    /// How long one address may take to finish the TLS handshake and answer.
    static let attemptTimeout: TimeInterval = 8

    /// Returns the Mac's answer and the address that worked.
    static func pair(using link: PairingLink, request: PairRequest) async throws -> (PairAccepted, String) {
        if let expires = link.expires, expires < Date() { throw PairingError.expired }
        var lastError = "no address answered"
        for host in link.hosts {
            do {
                return (try await attempt(host: host, link: link, request: request), host)
            } catch let error as PairingError {
                if case .unreachable(let detail) = error {
                    lastError = detail
                    continue
                }
                throw error
            }
        }
        throw PairingError.unreachable(lastError)
    }

    private static func attempt(host: String, link: PairingLink, request: PairRequest) async throws -> PairAccepted {
        let parameters = SecureTransport.parameters(keys: [PreSharedKey(identity: link.offerID, key: link.secret)])
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: link.port)!,
                                      using: parameters)
        let peer = PeerConnection<AgentMessage, ClientMessage>(connection: connection,
                                                               queue: DispatchQueue(label: "PadDeck pairing"))
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            peer.start { event in
                switch event {
                case .ready:
                    peer.send(.pairRequest(request))
                case .message(.pairAccepted(let accepted)):
                    if once.claim() { continuation.resume(returning: accepted) }
                    peer.close()
                case .message(.pairRejected(let reason)):
                    if once.claim() { continuation.resume(throwing: PairingError.rejected(reason)) }
                    peer.close()
                case .message:
                    break
                case .closed(let reason):
                    if once.claim() { continuation.resume(throwing: PairingError.unreachable(reason ?? "closed")) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + attemptTimeout) {
                if once.claim() { continuation.resume(throwing: PairingError.unreachable("no answer from \(host)")) }
                peer.close()
            }
        }
    }
}

/// Lets exactly one caller through, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
