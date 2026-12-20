import Foundation
import Network
import Testing
@testable import PadDeckAgentCore
@testable import PadDeckKit

/// Drives a real agent over loopback the way the iPad app does.
@Suite("Agent end to end", .serialized)
struct AgentEndToEndTests {
    typealias Client = PeerConnection<AgentMessage, ClientMessage>

    /// An agent with its own settings file and free ports, so it never meets a real installation. It reads Codex's
    /// usage only from `codexHome`, never from the real `~/.codex`.
    static func makeAgent(codexHome: URL? = nil) throws -> (Agent, URL, EventRecorder) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-test-\(UUID().uuidString)")
        let storeURL = folder.appendingPathComponent("agent.json")
        let store = try AgentStore(url: storeURL)
        try store.update {
            $0.port = UInt16.random(in: 40_000...44_000)
            $0.hookPort = UInt16.random(in: 44_001...48_000)
        }
        let agent = try Agent(options: Agent.Options(storeURL: storeURL, mediaEnabled: false, claudeEnabled: true,
                                                    webEnabled: false, codexHome: codexHome, calendarEnabled: false,
                                                    googleEnabled: false))
        let recorder = EventRecorder()
        agent.onEvent = { recorder.record($0) }
        return (agent, folder, recorder)
    }

    /// Opens a client connection and collects messages until `done` says stop.
    static func converse(host: String, port: UInt16, key: PreSharedKey, send first: [ClientMessage],
                         timeout: TimeInterval = 8,
                         until done: @escaping @Sendable ([AgentMessage], Client) -> Bool) async throws -> [AgentMessage] {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!,
                                      using: SecureTransport.parameters(keys: [key]))
        let client = Client(connection: connection, queue: DispatchQueue(label: "test.client"))
        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            let received = MessageLog()
            client.start { event in
                switch event {
                case .ready:
                    for message in first { client.send(message) }
                case .message(let message):
                    received.append(message)
                    if done(received.all, client), once.set() {
                        continuation.resume(returning: received.all)
                        client.close()
                    }
                case .closed(let reason):
                    if once.set() {
                        continuation.resume(throwing: TestFailure("Connection closed: \(reason ?? "clean")"))
                    }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.set() {
                    continuation.resume(throwing: TestFailure("Timed out; received \(received.all.count) messages"))
                    client.close()
                }
            }
        }
    }

    static func pair(_ agent: Agent, _ events: EventRecorder) async throws -> PairAccepted {
        agent.startPairing(.app)
        let link = try await events.first { event -> PairingLink? in
            if case .pairingOffer(let link) = event { return link }
            return nil
        }
        #expect(link.hosts.isEmpty == false)

        let request = PairRequest(deviceName: "Test iPad", model: "iPad16,3", systemVersion: "27.2", appVersion: "0.1")
        let messages = try await converse(host: "127.0.0.1", port: link.port,
                                          key: PreSharedKey(identity: link.offerID, key: link.secret),
                                          send: [.pairRequest(request)]) { messages, _ in
            messages.contains { if case .pairAccepted = $0 { true } else { false } }
        }
        guard case .pairAccepted(let accepted)? = messages.last else { throw TestFailure("No pairAccepted") }
        // The main listener restarts with the new key.
        _ = try await events.first { event -> Bool? in
            if case .listening = event { return true }
            return nil
        }
        return accepted
    }

    @Test func pairsThenStreamsStatsAndRunsActions() async throws {
        let (agent, folder, events) = try Self.makeAgent()
        defer { agent.stop(); try? FileManager.default.removeItem(at: folder) }
        agent.start()

        let accepted = try await Self.pair(agent, events)
        #expect(accepted.deviceKey.count == 32)
        #expect(agent.store.config.devices.map(\.name) == ["Test iPad"])

        let key = PreSharedKey(identity: accepted.deviceID, key: accepted.deviceKey)
        let hello = ClientHello(deviceID: accepted.deviceID, deviceName: "Test iPad", model: "iPad16,3",
                                systemVersion: "27.2", appVersion: "0.1")
        let messages = try await Self.converse(
            host: "127.0.0.1", port: accepted.port, key: key,
            send: [.hello(hello), .subscribe(topics: [.stats, .sessions]),
                   .perform(ActionRequest(id: 1, action: .shell(command: "echo hi"))), .ping(5)]
        ) { messages, _ in
            let stats = messages.filter { if case .stats = $0 { true } else { false } }.count
            let result = messages.contains { if case .actionResult = $0 { true } else { false } }
            return stats >= 2 && result
        }

        guard case .welcome(let welcome)? = messages.first else { throw TestFailure("First message was not welcome") }
        #expect(welcome.agentID == agent.store.config.agentID)
        #expect(welcome.capabilities.shellActions == false)
        #expect(messages.contains(.pong(5)))
        // Shell commands are off by default.
        #expect(messages.contains { message in
            if case .actionResult(let result) = message { return result.id == 1 && !result.ok }
            return false
        })
        let samples = messages.compactMap { message -> SystemStats? in
            if case .stats(let stats) = message { return stats }
            return nil
        }
        let last = try #require(samples.last)
        #expect(last.memory.total > 0)
        #expect(last.cpu.cores.count == ProcessInfo.processInfo.activeProcessorCount)
        #expect((0...1).contains(last.cpu.usage))
    }

    @Test func revokedKeysAreRefused() async throws {
        let (agent, folder, events) = try Self.makeAgent()
        defer { agent.stop(); try? FileManager.default.removeItem(at: folder) }
        agent.start()
        let accepted = try await Self.pair(agent, events)
        agent.revoke(deviceID: accepted.deviceID)
        try await Task.sleep(for: .milliseconds(800))
        let key = PreSharedKey(identity: accepted.deviceID, key: accepted.deviceKey)
        let hello = ClientHello(deviceID: accepted.deviceID, deviceName: "Test iPad", model: "iPad", systemVersion: "27",
                                appVersion: "0.1")
        do {
            _ = try await Self.converse(host: "127.0.0.1", port: accepted.port, key: key, send: [.hello(hello)],
                                        timeout: 3) { _, _ in true }
            Issue.record("A revoked key still got an answer")
        } catch let failure as TestFailure {
            // Refused during the TLS handshake (or nothing listens any more), not merely ignored.
            #expect(failure.description.hasPrefix("Connection closed"), "\(failure)")
        }
    }

    @Test func iPadSeesPlanUsageFromClaudeCodeAndCodex() async throws {
        let codexHome = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-codex-\(UUID().uuidString)")
        let logs = codexHome.appendingPathComponent("sessions/2026/12/19", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let reportedAt = Date().addingTimeInterval(-120)
        let event: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: reportedAt), "type": "event_msg",
            "payload": ["type": "token_count", "rate_limits": [
                "limit_id": "codex", "plan_type": "plus",
                "primary": ["used_percent": 31.0, "window_minutes": 300, "resets_at": reportedAt.timeIntervalSince1970 + 3600],
                "secondary": ["used_percent": 64.0, "window_minutes": 10080, "resets_at": reportedAt.timeIntervalSince1970 + 86400],
            ]],
        ]
        try JSONSerialization.data(withJSONObject: event).write(to: logs.appendingPathComponent("rollout-test.jsonl"))

        let (agent, folder, events) = try Self.makeAgent(codexHome: codexHome)
        defer { agent.stop(); try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: codexHome) }
        agent.start()
        let accepted = try await Self.pair(agent, events)
        let config = agent.store.config

        func post(_ body: Data, secret: String, method: String = "POST") async throws -> Int {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(config.hookPort)\(ClaudeBridge.statusPath)")!)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(secret, forHTTPHeaderField: "X-PadDeck-Secret")
            if method == "POST" { request.httpBody = body }
            return (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode ?? 0
        }
        let resets = Int(Date().timeIntervalSince1970) + 7200
        let status = try JSONSerialization.data(withJSONObject: [
            "session_id": "session-1", "model": ["id": "claude-opus-5-5", "display_name": "Opus"],
            "cost": ["total_cost_usd": 1.25],
            "rate_limits": ["five_hour": ["used_percentage": 42, "resets_at": resets],
                            "seven_day": ["used_percentage": 18, "resets_at": resets + 400_000]],
        ])
        #expect(try await post(status, secret: "wrong") == 401)
        #expect(try await post(Data("{".utf8), secret: config.hookSecret) == 400)
        #expect(try await post(Data(), secret: config.hookSecret, method: "GET") == 404)
        #expect(try await post(status, secret: config.hookSecret) == 200)

        let key = PreSharedKey(identity: accepted.deviceID, key: accepted.deviceKey)
        let hello = ClientHello(deviceID: accepted.deviceID, deviceName: "Test iPad", model: "iPad", systemVersion: "27",
                                appVersion: "0.1")
        let messages = try await Self.converse(host: "127.0.0.1", port: accepted.port, key: key,
                                               send: [.hello(hello), .subscribe(topics: [.sessions])]) { messages, _ in
            guard case .sessions(let snapshot)? = messages.last else { return false }
            return Set((snapshot.usage ?? []).map(\.tool)) == [.claudeCode, .codex]
        }
        guard case .sessions(let snapshot)? = messages.last else { throw TestFailure("No sessions snapshot") }
        let claude = try #require(snapshot.usage?.first { $0.tool == .claudeCode })
        #expect(claude.limits == [
            UsageLimit(windowMinutes: 300, usedPercent: 42, resetsAt: Date(timeIntervalSince1970: TimeInterval(resets))),
            UsageLimit(windowMinutes: 10080, usedPercent: 18, resetsAt: Date(timeIntervalSince1970: TimeInterval(resets + 400_000))),
        ])
        let codex = try #require(snapshot.usage?.first { $0.tool == .codex })
        #expect(codex.plan == "plus")
        #expect(codex.limits.map(\.usedPercent) == [31, 64])
        #expect(abs(codex.updatedAt.timeIntervalSince(reportedAt)) < 1)
        #expect(snapshot.statusLineInstalled == false)
        // Kept for the next run.
        let saved = folder.appendingPathComponent("usage.json")
        #expect(FileManager.default.fileExists(atPath: saved.path))
    }

    @Test func iPadAnswersAClaudeCodePermissionPrompt() async throws {
        let (agent, folder, events) = try Self.makeAgent()
        defer { agent.stop(); try? FileManager.default.removeItem(at: folder) }
        agent.start()
        let accepted = try await Self.pair(agent, events)
        let config = agent.store.config
        let key = PreSharedKey(identity: accepted.deviceID, key: accepted.deviceKey)
        let hello = ClientHello(deviceID: accepted.deviceID, deviceName: "Test iPad", model: "iPad", systemVersion: "27",
                                appVersion: "0.1")

        // The hook's HTTP request stays open until the iPad decides.
        let hookTask = Task { () -> (Int, Data) in
            try await Task.sleep(for: .milliseconds(600))
            let event: [String: Any] = [
                "hook_event_name": "PermissionRequest", "session_id": "session-1", "cwd": "/Users/me/projects/paddeck",
                "tool_name": "Bash", "tool_input": ["command": "rm -rf build", "description": "Clean"],
            ]
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(config.hookPort)/hooks/claude")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(config.hookSecret, forHTTPHeaderField: "X-PadDeck-Secret")
            request.httpBody = try JSONSerialization.data(withJSONObject: event)
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }

        let messages = try await Self.converse(
            host: "127.0.0.1", port: accepted.port, key: key,
            send: [.hello(hello), .subscribe(topics: [.sessions, .approvals])], timeout: 10
        ) { messages, client in
            guard case .sessions(let snapshot)? = messages.last else { return false }
            if let prompt = snapshot.permissions.first {
                client.send(.decide(PermissionDecision(requestID: prompt.id, behavior: .deny, message: "Not on Friday")))
                return false
            }
            return snapshot.sessions.first?.lastMessage == "Denied Bash from the iPad"
        }

        let (status, body) = try await hookTask.value
        #expect(status == 200)
        let output = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        let specific = output["hookSpecificOutput"] as? [String: Any]
        let decision = specific?["decision"] as? [String: Any]
        #expect(specific?["hookEventName"] as? String == "PermissionRequest")
        #expect(decision?["behavior"] as? String == "deny")
        #expect(decision?["message"] as? String == "Not on Friday")

        let prompts = messages.compactMap { message -> PermissionRequest? in
            if case .sessions(let snapshot) = message { return snapshot.permissions.first }
            return nil
        }
        #expect(prompts.first?.summary == "rm -rf build")
        #expect(prompts.first?.project == "paddeck")
    }

    @Test func hookRequestsNeedTheSecret() async throws {
        let (agent, folder, _) = try Self.makeAgent()
        defer { agent.stop(); try? FileManager.default.removeItem(at: folder) }
        agent.start()
        try await Task.sleep(for: .milliseconds(300))
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(agent.store.config.hookPort)/hooks/claude")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"hook_event_name":"Stop","session_id":"x"}"#.utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 401)
    }
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func set() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Keeps every agent event so a test can wait for one that may already have happened.
final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [AgentEvent] = []

    func record(_ event: AgentEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    /// The first recorded event `pick` maps to a value, waiting up to `timeout`. Matched events are consumed.
    func first<T>(timeout: TimeInterval = 5, _ pick: (AgentEvent) -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = take(pick) { return value }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TestFailure("Timed out waiting for an agent event")
    }

    private func take<T>(_ pick: (AgentEvent) -> T?) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let index = events.firstIndex(where: { pick($0) != nil }) else { return nil }
        return pick(events.remove(at: index))
    }
}

final class MessageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [AgentMessage] = []

    func append(_ message: AgentMessage) {
        lock.lock()
        messages.append(message)
        lock.unlock()
    }

    var all: [AgentMessage] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }
}
