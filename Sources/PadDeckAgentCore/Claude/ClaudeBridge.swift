import Foundation
import PadDeckKit

/// Tracks Claude Code sessions from hook events and lets the iPad answer permission prompts.
///
/// Claude Code's hooks post their event JSON to `http://127.0.0.1:<hookPort>/hooks/claude` with the agent's secret
/// in `X-PadDeck-Secret`. A `PermissionRequest` is held open until an iPad answers or the wait runs out. When no iPad
/// subscribes to approvals it is answered at once with no decision, so Claude Code shows its own prompt.
///
/// Only documented hook fields are used (see https://code.claude.com/docs/en/hooks.md); transcripts are not read,
/// because their format is internal to Claude Code. Plan usage comes from the status line's input, which PadDeck's
/// status line command posts to `/hooks/claude/status` (see https://code.claude.com/docs/en/statusline.md).
public final class ClaudeBridge: @unchecked Sendable {
    public static let hookPath = "/hooks/claude"
    /// Where the status line command sends its input, for plan usage.
    public static let statusPath = "/hooks/claude/status"

    let port: UInt16
    private let secret: String
    /// How long a permission prompt waits for the iPad before Claude Code falls back to its own prompt.
    let permissionWait: TimeInterval
    private let queue: DispatchQueue
    private var server: LocalHTTPServer?
    private var cleanupTimer: DispatchSourceTimer?

    private var sessions: [String: AISession] = [:]
    private var pending: [String: PendingPermission] = [:]
    let usage: UsageMonitor

    var onChange: (@Sendable (SessionsSnapshot) -> Void)?
    var onLog: (@Sendable (String) -> Void)?
    /// Whether an iPad answers prompts right now. Without one, prompts are not held.
    var hasApprovers: (@Sendable () -> Bool)?

    /// Read from the settings file at start and every 30 s, not on every update.
    public private(set) var hooksInstalled = false
    public private(set) var statusLineInstalled = false

    /// `usageURL` is where Claude Code's last plan usage is kept between runs; `codexHome` is Codex's folder, or nil
    /// to leave Codex out.
    init(port: UInt16, secret: String, permissionWait: TimeInterval, queue: DispatchQueue, usageURL: URL? = nil,
         codexHome: URL? = nil) {
        self.port = port
        self.secret = secret
        self.permissionWait = permissionWait
        self.queue = queue
        usage = UsageMonitor(queue: queue, storeURL: usageURL, codexHome: codexHome)
        usage.onChange = { [weak self] in self?.publish() }
    }

    func start() throws {
        let server = LocalHTTPServer(port: port, queue: queue) { [weak self] request, respond in
            guard let self else { return respond(.json([:])) }
            self.handle(request, respond: respond)
        }
        server.onListening = { [weak self] error in
            guard let self, let error else { return }
            self.onLog?("Claude Code's hooks can't use port \(self.port) (\(error.localizedDescription)), so its sessions, "
                        + "prompts and usage won't reach the iPad. Is another PadDeck agent running?")
        }
        try server.start()
        self.server = server
        refreshHookStatus()
        usage.start()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in self?.cleanUp() }
        cleanupTimer = timer
        timer.resume()
    }

    func stop() {
        server?.stop()
        cleanupTimer?.cancel()
        usage.stop()
        for permission in pending.values { permission.answer(nil) }
        pending.removeAll()
    }

    /// Returns whether anything changed.
    @discardableResult
    func refreshHookStatus() -> Bool {
        let installation = HookInstaller(port: port, secret: secret, permissionWait: permissionWait).installation()
        let before = (hooksInstalled, statusLineInstalled)
        hooksInstalled = installation.hooks == .installed
        statusLineInstalled = installation.statusLine == .installed
        return before != (hooksInstalled, statusLineInstalled)
    }

    /// Rereads the settings file now (after installing or removing the hooks) and tells the iPads.
    func hookStatusChanged() {
        if refreshHookStatus() { publish() }
    }

    var snapshot: SessionsSnapshot {
        let ordered = sessions.values.sorted { lhs, rhs in
            if (lhs.state == .ended) != (rhs.state == .ended) { return rhs.state == .ended }
            return lhs.updatedAt > rhs.updatedAt
        }
        return SessionsSnapshot(sessions: Array(ordered.prefix(24)),
                                permissions: pending.values.map(\.request).sorted { $0.createdAt < $1.createdAt },
                                usageToday: nil,
                                hooksInstalled: hooksInstalled,
                                usage: usage.all,
                                statusLineInstalled: statusLineInstalled)
    }

    /// Answers a pending prompt with the iPad's decision.
    func resolve(_ decision: PermissionDecision) {
        queue.async { [self] in
            guard let permission = pending.removeValue(forKey: decision.requestID) else { return }
            let tool = permission.request.toolName
            switch decision.behavior {
            case .allow:
                permission.answer(decision)
                update(permission.request.sessionID) { $0.state = .working }
                onLog?("Allowed \(tool) from the iPad.")
            case .deny:
                permission.answer(decision)
                update(permission.request.sessionID) { session in
                    session.state = .working
                    session.lastMessage = "Denied \(tool) from the iPad"
                }
                onLog?("Denied \(tool) from the iPad.")
            case .askOnMac:
                permission.answer(nil)
                update(permission.request.sessionID) { $0.state = .needsPermission }
                onLog?("Handed the \(tool) prompt back to the terminal.")
            }
        }
    }

    // MARK: Hook events

    private func handle(_ request: HTTPRequest, respond: @escaping @Sendable (HTTPResponse) -> Void) {
        guard request.method == "POST", request.path == Self.hookPath || request.path == Self.statusPath else {
            return respond(.text("Not found", status: 404))
        }
        // The custom header also stops web pages from posting here: browsers can't add it without CORS approval.
        guard let given = request.headers["x-paddeck-secret"], constantTimeEqual(given, secret) else {
            return respond(.text("Unauthorized", status: 401))
        }
        if request.path == Self.statusPath {
            guard let status = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] else {
                return respond(.text("Expected Claude Code's status line input", status: 400))
            }
            usage.recordClaudeStatus(status)
            return respond(.json([:]))
        }
        guard let event = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let name = event["hook_event_name"] as? String,
              let sessionID = event["session_id"] as? String else {
            return respond(.text("Expected a Claude Code hook event", status: 400))
        }
        let cwd = event["cwd"] as? String ?? ""

        switch name {
        case "SessionStart":
            update(sessionID, cwd: cwd) { session in
                session.state = .waitingForInput
                if let model = event["model"] as? String { session.model = model }
            }
        case "UserPromptSubmit":
            update(sessionID, cwd: cwd) { session in
                session.state = .working
                session.lastPrompt = (event["prompt"] as? String).map { Self.shorten($0, to: 240) }
                session.lastMessage = nil
                session.currentTool = nil
            }
        case "PreToolUse":
            update(sessionID, cwd: cwd) { session in
                session.state = .working
                session.currentTool = event["tool_name"] as? String
            }
        case "PostToolUse", "PostToolUseFailure":
            update(sessionID, cwd: cwd) { session in
                session.currentTool = nil
                if session.state == .needsPermission { session.state = .working }
            }
        case "Notification":
            update(sessionID, cwd: cwd) { session in
                if let message = event["message"] as? String { session.lastMessage = Self.shorten(message, to: 240) }
                switch event["notification_type"] as? String {
                case "idle_prompt": session.state = .waitingForInput
                case "permission_prompt": session.state = .needsPermission
                default: break
                }
            }
        case "Stop":
            update(sessionID, cwd: cwd) { session in
                session.state = .waitingForInput
                session.currentTool = nil
                if let text = event["last_assistant_message"] as? String, !text.isEmpty {
                    session.lastMessage = Self.shorten(text, to: 240)
                }
            }
        case "SessionEnd":
            update(sessionID, cwd: cwd) { session in
                session.state = .ended
                session.currentTool = nil
            }
            for (id, permission) in pending where permission.request.sessionID == sessionID {
                pending[id] = nil
                permission.answer(nil)
            }
        case "PermissionRequest":
            return holdPermission(event, sessionID: sessionID, cwd: cwd, respond: respond)
        default:
            break
        }
        respond(.json([:]))
    }

    private func holdPermission(_ event: [String: Any], sessionID: String, cwd: String,
                                respond: @escaping @Sendable (HTTPResponse) -> Void) {
        guard hasApprovers?() ?? false else {
            // Nobody answers on an iPad: let Claude Code ask in the terminal right away.
            update(sessionID, cwd: cwd) { $0.state = .needsPermission }
            return respond(.json([:]))
        }
        let toolName = event["tool_name"] as? String ?? "Tool"
        let input = event["tool_input"] as? [String: Any] ?? [:]
        let now = Date()
        let request = PermissionRequest(
            id: UUID().uuidString, sessionID: sessionID, tool: .claudeCode, project: Self.projectName(cwd),
            toolName: toolName, summary: Self.summary(tool: toolName, input: input),
            detail: Self.prettyJSON(input).map { Self.shorten($0, to: 4000) },
            createdAt: now, expiresAt: now.addingTimeInterval(permissionWait))

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let permission = self.pending.removeValue(forKey: request.id) else { return }
            permission.answer(nil)
            self.publish()
        }
        pending[request.id] = PendingPermission(request: request, respond: respond, timeout: timeout)
        queue.asyncAfter(deadline: .now() + permissionWait, execute: timeout)
        update(sessionID, cwd: cwd) { session in
            session.state = .needsPermission
            session.currentTool = toolName
        }
        onLog?("Claude Code asks to use \(toolName) in \(request.project); waiting for the iPad.")
    }

    // MARK: Sessions

    private func update(_ sessionID: String, cwd: String? = nil, _ change: (inout AISession) -> Void) {
        let now = Date()
        var session = sessions[sessionID] ?? AISession(
            id: sessionID, tool: .claudeCode, project: Self.projectName(cwd ?? ""), cwd: cwd ?? "",
            state: .waitingForInput, startedAt: now, updatedAt: now)
        if let cwd, !cwd.isEmpty, cwd != session.cwd {
            session.cwd = cwd
            session.project = Self.projectName(cwd)
        }
        change(&session)
        session.updatedAt = now
        sessions[sessionID] = session
        publish()
    }

    private func publish() {
        onChange?(snapshot)
    }

    private func cleanUp() {
        let now = Date()
        var changed = refreshHookStatus()
        for (id, session) in sessions {
            let age = now.timeIntervalSince(session.updatedAt)
            if session.state == .ended && age > 10 * 60 || age > 12 * 3600 {
                sessions[id] = nil
                changed = true
            } else if age > 30 * 60, session.state == .waitingForInput || session.state == .working {
                sessions[id]?.state = .idle
                changed = true
            }
        }
        if changed { publish() }
    }

    // MARK: Formatting

    static func projectName(_ cwd: String) -> String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty || cwd.isEmpty ? "Unknown project" : name
    }

    static func summary(tool: String, input: [String: Any]) -> String {
        let keys: [String]
        switch tool {
        case "Bash": keys = ["command"]
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit": keys = ["file_path", "notebook_path"]
        case "WebFetch": keys = ["url"]
        case "WebSearch": keys = ["query"]
        case "Glob", "Grep": keys = ["pattern"]
        default: keys = ["command", "file_path", "url", "query", "path", "pattern", "description"]
        }
        for key in keys {
            if let value = input[key] as? String, !value.isEmpty { return shorten(value, to: 300) }
        }
        if let first = input.values.first(where: { $0 is String }) as? String { return shorten(first, to: 300) }
        return tool
    }

    static func prettyJSON(_ object: [String: Any]) -> String? {
        guard !object.isEmpty, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func shorten(_ text: String, to limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= limit ? trimmed : String(trimmed.prefix(limit - 1)) + "…"
    }

    private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8), rhs = Array(b.utf8)
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// A permission prompt held open while the iPad decides.
struct PendingPermission {
    let request: PermissionRequest
    let respond: @Sendable (HTTPResponse) -> Void
    let timeout: DispatchWorkItem

    /// Sends Claude Code the decision, or no decision (its own prompt appears).
    func answer(_ decision: PermissionDecision?) {
        timeout.cancel()
        respond(.json(ClaudeHookOutput.permission(decision)))
    }
}

/// JSON that Claude Code expects back from hooks.
enum ClaudeHookOutput {
    /// `{}` leaves the decision to the terminal prompt.
    static func permission(_ decision: PermissionDecision?) -> [String: Any] {
        guard let decision, decision.behavior != .askOnMac else { return [:] }
        var body: [String: Any] = ["behavior": decision.behavior.rawValue]
        if decision.behavior == .deny {
            body["message"] = decision.message ?? "Denied from PadDeck on the iPad."
        }
        return ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": body]]
    }
}
