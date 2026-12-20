import Foundation
import PadDeckKit

/// An iPad that has paired with this Mac.
/// How a device talks to the agent.
public enum DeviceKind: String, Codable, Sendable {
    /// The native iPad app, over TLS with a pre-shared key.
    case app
    /// The web panel in Safari, over HTTPS with a bearer token.
    case web
}

public struct PairedDevice: Codable, Sendable, Identifiable, Equatable {
    /// The PSK identity, e.g. `dev-k3j9…`.
    public var id: String
    public var key: Data
    public var name: String
    public var model: String
    public var pairedAt: Date
    public var lastSeen: Date?
    /// Missing in files written before the web panel: those devices are app devices.
    public var kind: DeviceKind?

    public init(id: String, key: Data, name: String, model: String, pairedAt: Date, lastSeen: Date? = nil,
                kind: DeviceKind = .app) {
        self.id = id
        self.key = key
        self.name = name
        self.model = model
        self.pairedAt = pairedAt
        self.lastSeen = lastSeen
        self.kind = kind
    }

    public var isWeb: Bool { kind == .web }
}

public struct AgentConfig: Codable, Sendable, Equatable {
    public var agentID: String
    public var port: UInt16
    public var hookPort: UInt16
    /// Required in the Claude Code hook requests, so other local processes can't post fake events by accident.
    public var hookSecret: String
    public var allowShellActions: Bool
    /// How long a Claude Code permission prompt waits for an iPad before the terminal asks instead.
    public var permissionWaitSeconds: Int
    /// HTTPS port of the web panel.
    public var webPort: UInt16
    /// Plain HTTP port of the web panel's setup page, which hands out the certificate.
    public var setupPort: UInt16
    public var devices: [PairedDevice]

    public static let defaultWebPort: UInt16 = 47825
    public static let defaultSetupPort: UInt16 = 47826

    public init(agentID: String, port: UInt16, hookPort: UInt16, hookSecret: String, allowShellActions: Bool,
                permissionWaitSeconds: Int, webPort: UInt16 = defaultWebPort, setupPort: UInt16 = defaultSetupPort,
                devices: [PairedDevice]) {
        self.agentID = agentID
        self.port = port
        self.hookPort = hookPort
        self.hookSecret = hookSecret
        self.allowShellActions = allowShellActions
        self.permissionWaitSeconds = permissionWaitSeconds
        self.webPort = webPort
        self.setupPort = setupPort
        self.devices = devices
    }

    public static func makeDefault() -> AgentConfig {
        AgentConfig(agentID: UUID().uuidString, port: PadDeck.defaultPort, hookPort: PadDeck.defaultHookPort,
                    hookSecret: Data.random(count: 24).base64URLEncodedString(), allowShellActions: false,
                    permissionWaitSeconds: 60, devices: [])
    }

    /// Missing keys take their defaults, so older files keep working when settings are added.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AgentConfig.makeDefault()
        agentID = try container.decodeIfPresent(String.self, forKey: .agentID) ?? defaults.agentID
        port = try container.decodeIfPresent(UInt16.self, forKey: .port) ?? defaults.port
        hookPort = try container.decodeIfPresent(UInt16.self, forKey: .hookPort) ?? defaults.hookPort
        hookSecret = try container.decodeIfPresent(String.self, forKey: .hookSecret) ?? defaults.hookSecret
        allowShellActions = try container.decodeIfPresent(Bool.self, forKey: .allowShellActions) ?? false
        permissionWaitSeconds = try container.decodeIfPresent(Int.self, forKey: .permissionWaitSeconds) ?? 60
        webPort = try container.decodeIfPresent(UInt16.self, forKey: .webPort) ?? Self.defaultWebPort
        setupPort = try container.decodeIfPresent(UInt16.self, forKey: .setupPort) ?? Self.defaultSetupPort
        devices = try container.decodeIfPresent([PairedDevice].self, forKey: .devices) ?? []
    }
}

/// Loads and saves `agent.json`. The file holds the iPads' keys, so its folder is 0700 and the file 0600.
public final class AgentStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var _config: AgentConfig

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PadDeck", isDirectory: true)
            .appendingPathComponent("agent.json")
    }

    public init(url: URL = AgentStore.defaultURL) throws {
        self.url = url
        if let data = try? Data(contentsOf: url) {
            _config = try JSONDecoder.store.decode(AgentConfig.self, from: data)
        } else {
            _config = .makeDefault()
            try save(_config)
        }
    }

    public var config: AgentConfig {
        lock.lock()
        defer { lock.unlock() }
        return _config
    }

    /// Changes the configuration and writes it to disk.
    @discardableResult
    public func update(_ change: (inout AgentConfig) -> Void) throws -> AgentConfig {
        lock.lock()
        defer { lock.unlock() }
        var copy = _config
        change(&copy)
        guard copy != _config else { return copy }
        try save(copy)
        _config = copy
        return copy
    }

    private func save(_ config: AgentConfig) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let data = try JSONEncoder.store.encode(config)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

extension JSONEncoder {
    static var store: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var store: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
