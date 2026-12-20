import Foundation
import PadDeckKit
import Testing
@testable import PadDeckAgentCore

private func jsonLine(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

private func temporaryFolder(_ name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Suite("Codex usage")
struct CodexUsageTests {
    /// A `token_count` event shaped like the ones Codex writes.
    func tokenCount(at timestamp: String, fiveHour: Double, week: Double, limitID: String? = "codex",
                    plan: String = "team") -> String {
        var limits: [String: Any] = [
            "primary": ["used_percent": fiveHour, "window_minutes": 300, "resets_at": 1_797_532_546],
            "secondary": ["used_percent": week, "window_minutes": 10080, "resets_at": 1_798_019_092],
            "credits": ["has_credits": false, "unlimited": false, "balance": NSNull()],
            "plan_type": plan, "limit_name": NSNull(),
        ]
        limits["limit_id"] = limitID ?? NSNull()
        return jsonLine(["timestamp": timestamp, "type": "event_msg", "payload": [
            "type": "token_count", "rate_limits": limits,
            "info": ["total_token_usage": ["input_tokens": 1200, "output_tokens": 80, "total_tokens": 1280]],
        ]])
    }

    let chatter = [
        jsonLine(["timestamp": "2026-12-19T10:59:00.000Z", "type": "response_item",
                  "payload": ["type": "message", "role": "assistant", "content": "token_count is just a word here"]]),
        jsonLine(["timestamp": "2026-12-19T10:59:30.000Z", "type": "event_msg", "payload": ["type": "task_complete"]]),
    ]

    func writeLog(_ home: URL, day: String, name: String, lines: [String], modified: Date) throws {
        let folder = home.appendingPathComponent("sessions/\(day)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    func date(_ text: String) -> Date { CodexUsageReader.parseTimestamp(text)! }

    @Test func readsTheNewestGeneralLimit() throws {
        let home = try temporaryFolder("codex")
        try writeLog(home, day: "2026/12/19", name: "rollout-b.jsonl", lines: [
            jsonLine(["timestamp": "2026-12-19T10:58:00.000Z", "type": "session_meta", "payload": ["id": "b"]]),
            // A token count before the first reply has no limits yet.
            jsonLine(["timestamp": "2026-12-19T10:58:30.000Z", "type": "event_msg",
                      "payload": ["type": "token_count", "info": NSNull(), "rate_limits": NSNull()]]),
            tokenCount(at: "2026-12-19T11:00:00.000Z", fiveHour: 53, week: 20),
            // Another model's own limit isn't the plan's general limit.
            tokenCount(at: "2026-12-19T11:05:00.000Z", fiveHour: 99, week: 99, limitID: "codex_other"),
        ] + chatter, modified: date("2026-12-19T11:06:00Z"))

        var reader = CodexUsageReader(home: home)
        let first = reader.read()
        let usage = try #require(first)
        #expect(usage.tool == .codex)
        #expect(usage.plan == "team")
        #expect(usage.updatedAt == date("2026-12-19T11:00:00.000Z"))
        #expect(usage.limits == [
            UsageLimit(windowMinutes: 300, usedPercent: 53, resetsAt: Date(timeIntervalSince1970: 1_797_532_546)),
            UsageLimit(windowMinutes: 10080, usedPercent: 20, resetsAt: Date(timeIntervalSince1970: 1_798_019_092)),
        ])
        // Unchanged files come from the cache; an appended report is picked up.
        #expect(reader.read() == usage)
        let log = home.appendingPathComponent("sessions/2026/12/19/rollout-b.jsonl")
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((tokenCount(at: "2026-12-19T11:10:00.000Z", fiveHour: 60, week: 21) + "\n").utf8))
        try handle.close()
        #expect(reader.read()?.limits.first?.usedPercent == 60)
    }

    /// Two sessions side by side: the file written last isn't always the one with the latest report.
    @Test func takesTheLatestReportAcrossLogs() throws {
        let home = try temporaryFolder("codex")
        try writeLog(home, day: "2026/12/18", name: "rollout-a.jsonl",
                     lines: [tokenCount(at: "2026-12-19T09:00:00.000Z", fiveHour: 10, week: 5)] + chatter,
                     modified: date("2026-12-19T12:00:00Z"))
        try writeLog(home, day: "2026/12/19", name: "rollout-b.jsonl",
                     lines: [tokenCount(at: "2026-12-19T11:30:00.000Z", fiveHour: 40, week: 15)],
                     modified: date("2026-12-19T11:30:00Z"))
        var reader = CodexUsageReader(home: home)
        #expect(reader.read()?.limits.first?.usedPercent == 40)
    }

    @Test func findsAReportFarFromTheEnd() throws {
        let home = try temporaryFolder("codex")
        let filler = jsonLine(["type": "response_item", "payload": ["type": "message", "content": String(repeating: "x", count: 4000)]])
        try writeLog(home, day: "2026/12/19", name: "rollout-big.jsonl",
                     lines: [tokenCount(at: "2026-12-19T08:00:00.000Z", fiveHour: 7, week: 3)]
                        + Array(repeating: filler, count: 600),
                     modified: Date())
        var reader = CodexUsageReader(home: home)
        #expect(reader.read()?.limits.map(\.usedPercent) == [7, 3])
    }

    @Test func readsTheOlderRelativeResetTime() {
        let line = jsonLine(["timestamp": "2026-12-19T10:00:00Z", "type": "event_msg", "payload": [
            "type": "token_count",
            "rate_limits": ["primary": ["used_percent": 12.5, "window_minutes": 300, "resets_in_seconds": 3600]],
        ]])
        let usage = CodexUsageReader.usage(fromLine: Data(line.utf8), writtenAt: Date())
        #expect(usage?.limits == [UsageLimit(windowMinutes: 300, usedPercent: 12.5,
                                             resetsAt: date("2026-12-19T11:00:00Z"))])
        #expect(usage?.plan == nil)
    }

    @Test func ignoresWhatItDoesntRecognize() throws {
        let odd = [
            "{ not json",
            jsonLine(["type": "event_msg", "payload": ["type": "token_count", "rate_limits": ["primary": ["used_percent": true]]]]),
            jsonLine(["type": "event_msg", "payload": ["type": "token_count", "rate_limits": "soon"]]),
        ]
        for line in odd { #expect(CodexUsageReader.usage(fromLine: Data(line.utf8), writtenAt: Date()) == nil) }
        var missing = CodexUsageReader(home: try temporaryFolder("codex").appendingPathComponent("nothing-here"))
        #expect(missing.read() == nil)
    }
}

@Suite("Claude Code usage")
struct ClaudeUsageTests {
    final class Counter: @unchecked Sendable { var value = 0 }

    func status(fiveHour: Double, week: Double = 18, cost: Double = 0.42) -> [String: Any] {
        ["session_id": "s1", "cost": ["total_cost_usd": cost],
         "rate_limits": ["five_hour": ["used_percentage": fiveHour, "resets_at": 1_797_600_000],
                         "seven_day": ["used_percentage": week, "resets_at": 1_798_000_000]]]
    }

    @Test func readsTheStatusLineLimits() {
        let limits = UsageMonitor.claudeLimits(in: ["rate_limits": [
            "seven_day_opus": ["used_percentage": 7, "resets_at": "2026-12-22T09:00:00Z"],
            "five_hour": ["used_percentage": 42.5, "resets_at": 1_797_600_000],
            "seven_day": ["used_percentage": 18, "resets_at": 1_798_000_000_000.0],
            "broken": ["used_percentage": "lots"],
        ]])
        #expect(limits == [
            UsageLimit(windowMinutes: 300, usedPercent: 42.5, resetsAt: Date(timeIntervalSince1970: 1_797_600_000)),
            UsageLimit(windowMinutes: 10080, usedPercent: 18, resetsAt: Date(timeIntervalSince1970: 1_798_000_000)),
            UsageLimit(windowMinutes: 10080, usedPercent: 7, resetsAt: CodexUsageReader.parseTimestamp("2026-12-22T09:00:00Z"),
                       model: "Opus"),
        ])
        #expect(UsageMonitor.claudeLimits(in: ["model": ["display_name": "Opus"]]).isEmpty)
    }

    @Test func keepsTheLastNumbersAndSendsRepeatsOnlyNowAndThen() throws {
        let store = try temporaryFolder("usage").appendingPathComponent("usage.json")
        let monitor = UsageMonitor(queue: DispatchQueue(label: "test"), storeURL: store, codexHome: nil)
        let changes = Counter()
        monitor.onChange = { changes.value += 1 }
        let start = Date(timeIntervalSince1970: 1_797_590_000)

        // A session's first update comes before any reply, without numbers: nothing to say yet.
        monitor.recordClaudeStatus(["session_id": "s1", "cost": ["total_cost_usd": 0]], at: start)
        #expect(monitor.claude == nil && changes.value == 0)

        monitor.recordClaudeStatus(status(fiveHour: 42), at: start.addingTimeInterval(1))
        #expect(monitor.claude?.limits.map(\.usedPercent) == [42, 18])
        #expect(changes.value == 1)

        // The same numbers again soon are kept quiet; a minute on they go out, so "as of" stays right.
        monitor.recordClaudeStatus(status(fiveHour: 42), at: start.addingTimeInterval(20))
        #expect(changes.value == 1)
        monitor.recordClaudeStatus(status(fiveHour: 42), at: start.addingTimeInterval(62))
        #expect(changes.value == 2)
        #expect(monitor.claude?.updatedAt == start.addingTimeInterval(62))

        // Another session's first update, without numbers, leaves the last ones alone.
        monitor.recordClaudeStatus(["session_id": "s2", "cost": ["total_cost_usd": 0.5]], at: start.addingTimeInterval(70))
        #expect(monitor.claude?.limits.map(\.usedPercent) == [42, 18])

        // New numbers go out at once, and are there for the next run.
        monitor.recordClaudeStatus(status(fiveHour: 43), at: start.addingTimeInterval(71))
        #expect(changes.value == 3)
        let next = UsageMonitor(queue: DispatchQueue(label: "test"), storeURL: store, codexHome: nil)
        #expect(next.claude == monitor.claude)
    }

    /// Behind a gateway with a spending cap, Claude Code reports `spend_limit` with dollars and a period. The Agent
    /// SDK's `utilization` is a fraction, not a percentage, so it isn't read as one.
    @Test func readsASpendLimitAndIgnoresFractions() {
        let limits = UsageMonitor.claudeLimits(in: ["rate_limits": [
            "spend_limit": ["used_percentage": 24.8, "resets_at": 1_798_500_000, "used_usd": 12.4, "limit_usd": 50,
                            "period": "monthly"],
            "seven_day": ["utilization": 0.4, "resets_at": 1_798_000_000],
        ]])
        #expect(limits == [UsageLimit(windowMinutes: 43200, usedPercent: 24.8,
                                      resetsAt: Date(timeIntervalSince1970: 1_798_500_000), name: "spend limit",
                                      spentUSD: 12.4, limitUSD: 50)])
    }

    /// Claude Code drops a window from its status line once the window resets, until the next reply. The panel
    /// should still show that window, as started over.
    @Test func keepsAWindowClaudeCodeDroppedAfterItReset() {
        let monitor = UsageMonitor(queue: DispatchQueue(label: "test"), storeURL: nil, codexHome: nil)
        let start = Date(timeIntervalSince1970: 1_797_590_000)
        monitor.recordClaudeStatus(status(fiveHour: 64, week: 30), at: start)
        monitor.recordClaudeStatus(["session_id": "s1", "cost": ["total_cost_usd": 2.0], "rate_limits": [
            "seven_day": ["used_percentage": 31, "resets_at": 1_798_000_000],
        ]], at: start.addingTimeInterval(4 * 3600))
        #expect(monitor.claude?.limits == [
            UsageLimit(windowMinutes: 300, usedPercent: 64, resetsAt: Date(timeIntervalSince1970: 1_797_600_000)),
            UsageLimit(windowMinutes: 10080, usedPercent: 31, resetsAt: Date(timeIntervalSince1970: 1_798_000_000)),
        ])

        // Missing for longer than a 5-hour window after its reset: no longer part of the plan.
        monitor.recordClaudeStatus(["session_id": "s1", "cost": ["total_cost_usd": 2.5], "rate_limits": [
            "seven_day": ["used_percentage": 33, "resets_at": 1_798_000_000],
        ]], at: Date(timeIntervalSince1970: 1_797_600_000 + 5 * 3600 + 1))
        #expect(monitor.claude?.limits.map(\.windowMinutes) == [10080])
    }

    /// A window that disappears before its reset didn't reset: the plan changed, so it goes.
    @Test func dropsAWindowThatWentMissingBeforeItsReset() {
        let monitor = UsageMonitor(queue: DispatchQueue(label: "test"), storeURL: nil, codexHome: nil)
        monitor.recordClaudeStatus(status(fiveHour: 64, week: 30), at: Date(timeIntervalSince1970: 1_797_590_000))
        monitor.recordClaudeStatus(["session_id": "s1", "cost": ["total_cost_usd": 2.0], "rate_limits": [
            "seven_day": ["used_percentage": 31, "resets_at": 1_798_000_000],
        ]], at: Date(timeIntervalSince1970: 1_797_595_000))
        #expect(monitor.claude?.limits.map(\.windowMinutes) == [10080])
    }

    /// Without a Pro, Max or Ultra plan, Claude Code reports no limits: say so once it has replied.
    @Test func reportsNoLimitsAfterAReply() {
        let monitor = UsageMonitor(queue: DispatchQueue(label: "test"), storeURL: nil, codexHome: nil)
        monitor.recordClaudeStatus(["session_id": "s1", "cost": ["total_cost_usd": 0.02]])
        #expect(monitor.claude?.limits == [])
    }
}

@Suite("Status line installer")
struct StatusLineInstallerTests {
    func settingsFile(_ object: [String: Any]?) throws -> URL {
        let url = try temporaryFolder("statusline").appendingPathComponent("settings.json")
        if let object {
            try JSONSerialization.data(withJSONObject: object).write(to: url)
        }
        return url
    }

    func read(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    func installer(_ url: URL, secret: String = "s3cret", port: UInt16 = 47824) -> HookInstaller {
        HookInstaller(port: port, secret: secret, permissionWait: 60, settingsURL: url)
    }

    @Test func addsAQuietStatusLineAndRemovesIt() throws {
        let url = try settingsFile(["model": "opus"])
        try installer(url).install()
        let command = try #require((try read(url)["statusLine"] as? [String: Any])?["command"] as? String)
        #expect(command.hasPrefix("/usr/bin/curl -s --max-time 1 "))
        #expect(command.contains("http://127.0.0.1:47824/hooks/claude/status"))
        #expect(command.hasSuffix(" || true"))
        #expect(installer(url).installation() == HookInstaller.Installation(hooks: .installed, statusLine: .installed))

        try installer(url).uninstall()
        let after = try read(url)
        #expect(after["statusLine"] == nil)
        #expect(after["model"] as? String == "opus")
        #expect(installer(url).status() == .notInstalled)
    }

    @Test func wrapsTheUsersStatusLineAndPutsItBack() throws {
        let mine = #"~/.claude/statusline.sh --style "it's mine" | head -1 # keep"#
        let url = try settingsFile(["statusLine": ["type": "command", "command": mine, "padding": 0]])
        try installer(url).install()
        let wrapped = try read(url)["statusLine"] as! [String: Any]
        #expect(wrapped["padding"] as? Int == 0)
        #expect(HookInstaller.parseStatusLine(wrapped["command"] as! String) == .padDeck(original: mine))

        // Hooks from before the usage widget, without the status line, need an update.
        var settings = try read(url)
        settings["statusLine"] = ["type": "command", "command": mine, "padding": 0]
        try JSONSerialization.data(withJSONObject: settings).write(to: url)
        #expect(installer(url).installation() == HookInstaller.Installation(hooks: .installed, statusLine: .notInstalled))
        #expect(installer(url).status() == .outdated)
        try installer(url).install()

        // A new secret rewraps the same command instead of wrapping the wrapper.
        #expect(installer(url, secret: "other").status() == .outdated)
        try installer(url, secret: "other").install()
        let rewrapped = try read(url)["statusLine"] as! [String: Any]
        #expect(HookInstaller.parseStatusLine(rewrapped["command"] as! String) == .padDeck(original: mine))
        #expect((rewrapped["command"] as! String).components(separatedBy: "X-PadDeck-Secret").count == 2)

        try installer(url, secret: "other").uninstall()
        let restored = try read(url)["statusLine"] as! [String: Any]
        #expect(restored["command"] as? String == mine)
        #expect(restored["padding"] as? Int == 0)
        #expect(restored["type"] as? String == "command")
    }

    @Test func leavesAChangedWrapperAlone() throws {
        let url = try settingsFile(nil)
        let generated = installer(url).statusLineCommand(wrapping: "my-status")
        let edited = generated.replacingOccurrences(of: "2>&1; printf", with: "2>&1; rm -rf /tmp/x; printf")
        try JSONSerialization.data(withJSONObject: ["statusLine": ["type": "command", "command": edited]]).write(to: url)
        let before = try Data(contentsOf: url)
        #expect(throws: HookInstaller.InstallError.self) { try installer(url).install() }
        #expect(throws: HookInstaller.InstallError.self) { try installer(url).uninstall() }
        #expect(try Data(contentsOf: url) == before)
        #expect(installer(url).installation().statusLine == .outdated)
    }

    @Test func quotingRoundTrips() {
        for text in ["plain", "it's", "'", "''", #"'\''"#, "a\nb", #"$HOME "$(date)" `x` \ ; # | &&"#, ""] {
            #expect(HookInstaller.shellUnquoted(HookInstaller.shellQuoted(text)) == text)
        }
        #expect(HookInstaller.shellUnquoted("'unbalanced") == nil)
        #expect(HookInstaller.shellUnquoted(#"'a'b'"#) == nil)
    }

    /// What Claude Code sees from the wrapped command must be exactly what the user's command printed, and the agent
    /// must get the input.
    @Test func wrappedCommandsBehaveLikeTheOriginalAndReport() throws {
        let received = Received()
        let queue = DispatchQueue(label: "statusline-test")
        var server: LocalHTTPServer?
        var port: UInt16 = 0
        // A random port may belong to another process (they're in macOS's range for outgoing connections), which
        // the server only finds out once it tries to listen.
        for _ in 0..<20 where server == nil {
            port = UInt16.random(in: 58_001...60_000)
            let candidate = LocalHTTPServer(port: port, queue: queue) { request, respond in
                received.add(request)
                respond(.json([:]))
            }
            let outcome = ListenOutcome()
            candidate.onListening = { outcome.finish(listening: $0 == nil) }
            if (try? candidate.start()) != nil, outcome.wait() {
                server = candidate
            } else {
                candidate.stop()
            }
        }
        let running = try #require(server)
        defer { running.stop() }

        let input = #"{"session_id":"s1","model":{"display_name":"Opus"},"cwd":"/tmp/it's here","rate_limits":{}}"# + "\n"
        let originals = [
            "cat",
            #"read -r line || echo "no newline"; printf 'length %s\n' "${#line}""#,
            // PadDeck's variable isn't exported, so scripts the command runs don't see it.
            #"sh -c 'echo "[$paddeck_in]"'"#,
            #"echo "it's $((6 * 7))" && echo second # a comment"#,
            "printf 'first\\n'\nprintf 'second\\n'",
            "cat | wc -c | tr -d ' '",
            "echo partial; exit 3",
        ]
        let installer = HookInstaller(port: port, secret: "s3cret", permissionWait: 60,
                                      settingsURL: URL(fileURLWithPath: "/dev/null"))
        for original in originals {
            let expected = try shell(original, input: input)
            let wrapped = try shell(installer.statusLineCommand(wrapping: original), input: input)
            #expect(wrapped.output == expected.output, "\(original)")
            #expect(wrapped.status == expected.status, "\(original)")
        }
        let quiet = try shell(installer.statusLineCommand(wrapping: nil), input: input)
        #expect(quiet.output.isEmpty && quiet.status == 0)

        let requests = received.all
        #expect(requests.count == originals.count + 1)
        #expect(requests.allSatisfy { $0.path == ClaudeBridge.statusPath && $0.headers["x-paddeck-secret"] == "s3cret" })
        #expect(requests.allSatisfy { String(decoding: $0.body, as: UTF8.self) == input })

        // With the agent gone, the user's status line still works and nothing extra is printed.
        running.stop()
        Thread.sleep(forTimeInterval: 0.1)
        let alone = try shell(installer.statusLineCommand(wrapping: "echo still here"), input: input)
        #expect(alone.output == "still here\n" && alone.status == 0)
    }

    final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [HTTPRequest] = []
        func add(_ request: HTTPRequest) { lock.withLock { requests.append(request) } }
        var all: [HTTPRequest] { lock.withLock { requests } }
    }

    func shell(_ command: String, input: String) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: output, as: UTF8.self), process.terminationStatus)
    }
}

/// Whether a server got to listen.
private final class ListenOutcome: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var listening = false

    func finish(listening: Bool) {
        lock.withLock { self.listening = listening }
        done.signal()
    }

    /// True once the server listens; false when it can't, or hasn't said within 2 seconds.
    func wait() -> Bool {
        guard done.wait(timeout: .now() + 2) == .success else { return false }
        return lock.withLock { listening }
    }
}
