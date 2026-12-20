import Foundation

public enum AITool: String, Codable, Sendable, CaseIterable {
    case claudeCode, codex

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }
}

public enum SessionState: String, Codable, Sendable {
    /// The agent is running a turn.
    case working
    /// A permission prompt is waiting for an answer.
    case needsPermission
    /// The turn ended; the agent waits for the user's next prompt.
    case waitingForInput
    /// Nothing happened for a while.
    case idle
    case ended
}

public struct TokenUsage: Codable, Sendable, Equatable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int

    public var total: Int { input + output + cacheRead + cacheWrite }

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(input: lhs.input + rhs.input, output: lhs.output + rhs.output,
                   cacheRead: lhs.cacheRead + rhs.cacheRead, cacheWrite: lhs.cacheWrite + rhs.cacheWrite)
    }
}

/// A coding-agent session on the Mac.
public struct AISession: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var tool: AITool
    /// Last path component of `cwd`.
    public var project: String
    public var cwd: String
    public var state: SessionState
    public var lastPrompt: String?
    /// The latest notification or assistant message, shortened.
    public var lastMessage: String?
    /// The tool the agent is using right now, e.g. "Bash".
    public var currentTool: String?
    public var model: String?
    public var startedAt: Date
    public var updatedAt: Date
    public var tokens: TokenUsage?

    public init(id: String, tool: AITool, project: String, cwd: String, state: SessionState, lastPrompt: String? = nil,
                lastMessage: String? = nil, currentTool: String? = nil, model: String? = nil, startedAt: Date,
                updatedAt: Date, tokens: TokenUsage? = nil) {
        self.id = id
        self.tool = tool
        self.project = project
        self.cwd = cwd
        self.state = state
        self.lastPrompt = lastPrompt
        self.lastMessage = lastMessage
        self.currentTool = currentTool
        self.model = model
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.tokens = tokens
    }
}

/// A permission prompt that the iPad can answer.
public struct PermissionRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var sessionID: String
    public var tool: AITool
    public var project: String
    /// The tool asking, e.g. "Bash", "Edit", "WebFetch".
    public var toolName: String
    /// One line: the command, file or URL.
    public var summary: String
    /// The full tool input, pretty-printed and shortened.
    public var detail: String?
    public var createdAt: Date
    /// After this the Mac falls back to its own prompt.
    public var expiresAt: Date

    public init(id: String, sessionID: String, tool: AITool, project: String, toolName: String, summary: String,
                detail: String?, createdAt: Date, expiresAt: Date) {
        self.id = id
        self.sessionID = sessionID
        self.tool = tool
        self.project = project
        self.toolName = toolName
        self.summary = summary
        self.detail = detail
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public enum PermissionBehavior: String, Codable, Sendable {
    case allow, deny
    /// Release the prompt so the coding agent asks in the Mac's terminal instead.
    case askOnMac
}

public struct PermissionDecision: Codable, Sendable, Equatable {
    public var requestID: String
    public var behavior: PermissionBehavior
    /// Shown to the coding agent with a denial.
    public var message: String?

    public init(requestID: String, behavior: PermissionBehavior, message: String? = nil) {
        self.requestID = requestID
        self.behavior = behavior
        self.message = message
    }
}

/// One of a coding agent's plan limits, such as the 5-hour or the weekly limit.
public struct UsageLimit: Codable, Sendable, Equatable {
    /// The window's length in minutes: 300 for five hours, 10080 for a week. Nil when the tool doesn't say.
    public var windowMinutes: Int?
    /// How much of the limit is used, in percent. Can go past 100 when the plan allows going over.
    public var usedPercent: Double
    /// When the window starts over.
    public var resetsAt: Date?
    /// The model the limit is for, such as "Opus", when it isn't the plan's general limit.
    public var model: String?
    /// What the limit is, when it isn't a usage limit: "spend limit" for a spending cap.
    public var name: String?
    /// For a spending cap: dollars spent so far, and the cap.
    public var spentUSD: Double?
    public var limitUSD: Double?

    public init(windowMinutes: Int?, usedPercent: Double, resetsAt: Date?, model: String? = nil, name: String? = nil,
                spentUSD: Double? = nil, limitUSD: Double? = nil) {
        self.windowMinutes = windowMinutes
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.model = model
        self.name = name
        self.spentUSD = spentUSD
        self.limitUSD = limitUSD
    }

    /// Whether two reports are about the same limit.
    public func isSameLimit(as other: UsageLimit) -> Bool {
        windowMinutes == other.windowMinutes && model == other.model && name == other.name
    }
}

/// How much of its plan a coding agent has used, as the agent itself last reported it.
public struct AIUsage: Codable, Sendable, Equatable {
    public var tool: AITool
    /// The plan, when the tool reports it, such as "team" or "pro".
    public var plan: String?
    /// The plan's limits, shortest window first. Empty when the tool reported none, as with an API key.
    public var limits: [UsageLimit]
    /// When the tool reported these numbers.
    public var updatedAt: Date

    public init(tool: AITool, plan: String? = nil, limits: [UsageLimit], updatedAt: Date) {
        self.tool = tool
        self.plan = plan
        self.limits = limits
        self.updatedAt = updatedAt
    }
}

public struct SessionsSnapshot: Codable, Sendable, Equatable {
    public var sessions: [AISession]
    public var permissions: [PermissionRequest]
    /// Tokens used today across all sessions. Not filled in yet.
    public var usageToday: TokenUsage?
    /// Whether the Claude Code hooks are installed on the Mac.
    public var hooksInstalled: Bool
    /// Plan usage of each coding agent that reported any. Missing from agents older than the usage widget.
    public var usage: [AIUsage]?
    /// Whether Claude Code's status line reports plan usage to the agent.
    public var statusLineInstalled: Bool?

    public init(sessions: [AISession] = [], permissions: [PermissionRequest] = [], usageToday: TokenUsage? = nil,
                hooksInstalled: Bool = false, usage: [AIUsage]? = nil, statusLineInstalled: Bool? = nil) {
        self.sessions = sessions
        self.permissions = permissions
        self.usageToday = usageToday
        self.hooksInstalled = hooksInstalled
        self.usage = usage
        self.statusLineInstalled = statusLineInstalled
    }
}
