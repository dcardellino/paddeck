import Foundation

/// What a client subscribes to. The agent samples only topics someone is looking at.
public enum Topic: String, Codable, Sendable, CaseIterable {
    case stats, media, sessions
    /// The iPad answers coding-agent permission prompts. Without a subscriber, prompts stay in the terminal.
    case approvals
    /// Events from the Mac's calendars and Google Calendar (used by the web panel).
    case calendar
    /// Gmail's inbox, read on the Mac (used by the web panel).
    case mail
}

public struct ClientHello: Codable, Sendable, Equatable {
    /// The device's PSK identity, issued at pairing.
    public var deviceID: String
    public var deviceName: String
    public var model: String
    public var systemVersion: String
    public var appVersion: String
    public var protocolVersion: Int

    public init(deviceID: String, deviceName: String, model: String, systemVersion: String, appVersion: String,
                protocolVersion: Int = PadDeck.protocolVersion) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.model = model
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.protocolVersion = protocolVersion
    }
}

public struct MachineInfo: Codable, Sendable, Equatable {
    public var computerName: String
    /// Model identifier, e.g. `Mac15,8`.
    public var model: String
    /// e.g. "Apple M3 Max".
    public var chip: String
    public var cores: Int
    public var memory: UInt64
    public var osVersion: String

    public init(computerName: String, model: String, chip: String, cores: Int, memory: UInt64, osVersion: String) {
        self.computerName = computerName
        self.model = model
        self.chip = chip
        self.cores = cores
        self.memory = memory
        self.osVersion = osVersion
    }
}

public struct AgentCapabilities: Codable, Sendable, Equatable {
    /// Key combinations and media keys need the Accessibility permission.
    public var accessibility: Bool
    public var shellActions: Bool
    public var claudeHooks: Bool
    public var media: Bool

    public init(accessibility: Bool, shellActions: Bool, claudeHooks: Bool, media: Bool) {
        self.accessibility = accessibility
        self.shellActions = shellActions
        self.claudeHooks = claudeHooks
        self.media = media
    }
}

public struct AgentWelcome: Codable, Sendable, Equatable {
    public var agentID: String
    public var agentName: String
    public var agentVersion: String
    public var protocolVersion: Int
    public var machine: MachineInfo
    public var capabilities: AgentCapabilities
    /// The ETag of the web panel's current `/layout.json`, so a panel that reconnects sees whether its screens changed.
    public var layoutTag: String?
    /// The version of the web panel's files the agent serves (a digest), so a panel that reconnects after PadDeck was
    /// updated sees that it runs older ones, and reloads.
    public var panelTag: String?

    public init(agentID: String, agentName: String, agentVersion: String, protocolVersion: Int = PadDeck.protocolVersion,
                machine: MachineInfo, capabilities: AgentCapabilities, layoutTag: String? = nil,
                panelTag: String? = nil) {
        self.agentID = agentID
        self.agentName = agentName
        self.agentVersion = agentVersion
        self.protocolVersion = protocolVersion
        self.machine = machine
        self.capabilities = capabilities
        self.layoutTag = layoutTag
        self.panelTag = panelTag
    }
}

public struct Notice: Codable, Sendable, Equatable {
    public enum Level: String, Codable, Sendable { case info, warning, error }
    public var level: Level
    public var text: String

    public init(level: Level, text: String) {
        self.level = level
        self.text = text
    }
}

public struct PairRequest: Codable, Sendable, Equatable {
    public var deviceName: String
    public var model: String
    public var systemVersion: String
    public var appVersion: String

    public init(deviceName: String, model: String, systemVersion: String, appVersion: String) {
        self.deviceName = deviceName
        self.model = model
        self.systemVersion = systemVersion
        self.appVersion = appVersion
    }
}

public struct PairAccepted: Codable, Sendable, Equatable {
    public var agentID: String
    public var agentName: String
    /// The device's PSK identity for all later connections.
    public var deviceID: String
    /// The device's 32-byte key. Store it in the Keychain.
    public var deviceKey: Data
    /// Port of the agent's main listener.
    public var port: UInt16
    public var hosts: [String]

    public init(agentID: String, agentName: String, deviceID: String, deviceKey: Data, port: UInt16, hosts: [String]) {
        self.agentID = agentID
        self.agentName = agentName
        self.deviceID = deviceID
        self.deviceKey = deviceKey
        self.port = port
        self.hosts = hosts
    }
}

/// iPad → Mac.
public enum ClientMessage: Codable, Sendable, Equatable {
    case hello(ClientHello)
    case subscribe(topics: [Topic])
    case perform(ActionRequest)
    case decide(PermissionDecision)
    case ping(UInt64)
    /// Only accepted by the pairing listener.
    case pairRequest(PairRequest)
    /// Asks the Mac for calendar access. macOS shows its prompt on the Mac.
    case requestCalendarAccess
}

/// Mac → iPad.
public enum AgentMessage: Codable, Sendable, Equatable {
    case welcome(AgentWelcome)
    case stats(SystemStats)
    case nowPlaying(NowPlaying?)
    case audio(AudioState)
    case sessions(SessionsSnapshot)
    case calendar(CalendarSnapshot)
    case mail(MailSnapshot)
    case actionResult(ActionResult)
    case notice(Notice)
    case pong(UInt64)
    case pairAccepted(PairAccepted)
    case pairRejected(reason: String)
    /// Sent before the agent closes a connection on purpose.
    case goodbye(reason: String)
    /// The web panel's screens changed: it fetches `/layout.json` again. Only web panels get it.
    case layoutChanged(tag: String)
}
