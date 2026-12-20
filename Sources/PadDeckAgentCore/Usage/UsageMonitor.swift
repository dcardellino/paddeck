import Foundation
import PadDeckKit

/// Keeps the coding agents' plan usage: Claude Code's from its status line, Codex's from its session logs.
///
/// Claude Code's numbers arrive with every status line update, which PadDeck's status line command forwards (see
/// `HookInstaller`). They're saved, so the panel shows the last numbers after the agent restarts. Codex's are read
/// from its logs every 15 seconds, off the agent's queue.
final class UsageMonitor: @unchecked Sendable {
    /// Status line updates come several times a second while Claude Code works. Unchanged numbers are passed on at
    /// most this often, which keeps the panel's "as of" honest without flooding it.
    static let unchangedInterval: TimeInterval = 60

    private let queue: DispatchQueue
    private let readQueue = DispatchQueue(label: "PadDeck.usage", qos: .utility)
    private let storeURL: URL?
    /// Only used on `readQueue`.
    private var codexReader: CodexUsageReader?
    private var timer: DispatchSourceTimer?

    private(set) var claude: AIUsage?
    private(set) var codex: AIUsage?
    private var claudeSentAt: Date?

    /// Called on the agent's queue when there's something new to show.
    var onChange: (() -> Void)?

    init(queue: DispatchQueue, storeURL: URL?, codexHome: URL?) {
        self.queue = queue
        self.storeURL = storeURL
        codexReader = codexHome.map { CodexUsageReader(home: $0) }
        if let storeURL, let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder.store.decode(SavedUsage.self, from: data) {
            claude = saved.claudeCode
        }
    }

    var all: [AIUsage] { [claude, codex].compactMap { $0 } }

    func start() {
        guard codexReader != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 15, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in self?.refreshCodex() }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func refreshCodex() {
        readQueue.async { [weak self] in
            guard let self, var reader = self.codexReader else { return }
            let usage = reader.read()
            self.codexReader = reader
            self.queue.async {
                guard usage != self.codex else { return }
                self.codex = usage
                self.onChange?()
            }
        }
    }

    // MARK: Claude Code

    /// Takes one status line update. Call on the agent's queue.
    func recordClaudeStatus(_ status: [String: Any], at now: Date = Date()) {
        let fresh = Self.claudeLimits(in: status)
        let previous = claude
        if fresh.isEmpty {
            // The status line can arrive before a session's first reply, without numbers. Keep what's known; say
            // "no limits" only when nothing ever came, and only once Claude Code has answered (it reports a cost).
            guard previous == nil, Self.hasReplied(status) else { return }
        }
        // Claude Code leaves out a window once it has reset, until the next reply brings new numbers. Keeping the old
        // report lets the panel show it as started over instead of dropping the row. A window that went missing before
        // its reset, or wasn't reported again within a window's length after it, is gone: a different plan.
        let kept = (previous?.limits ?? []).filter { old in
            guard !fresh.contains(where: { $0.isSameLimit(as: old) }), let reset = old.resetsAt else { return false }
            return reset <= now && now.timeIntervalSince(reset) < Double(old.windowMinutes ?? 300) * 60
        }
        let usage = AIUsage(tool: .claudeCode, limits: Self.sorted(fresh + kept), updatedAt: now)
        claude = usage
        let changed = previous?.limits != usage.limits
        if changed || claudeSentAt.map({ now.timeIntervalSince($0) >= Self.unchangedInterval }) ?? true {
            claudeSentAt = now
            save()
            onChange?()
        }
    }

    /// The limits in a status line update, shortest window first. Claude Code reports `rate_limits` with `five_hour`
    /// and `seven_day` windows for Pro, Max and Ultra plans (`used_percentage` from 0 to 100, `resets_at` in seconds
    /// since 1970), and `spend_limit` behind a gateway that caps spending. Any other window it adds is shown too.
    static func claudeLimits(in status: [String: Any]) -> [UsageLimit] {
        guard let windows = status["rate_limits"] as? [String: Any] else { return [] }
        var limits: [UsageLimit] = []
        for (key, value) in windows {
            guard let window = value as? [String: Any],
                  let used = CodexUsageReader.number(window["used_percentage"]) else { continue }
            if key == "spend_limit" {
                let periods = ["daily": 1440, "weekly": 10080, "monthly": 43200]
                limits.append(UsageLimit(windowMinutes: (window["period"] as? String).flatMap { periods[$0] },
                                         usedPercent: max(0, used), resetsAt: date(window["resets_at"]),
                                         name: "spend limit", spentUSD: CodexUsageReader.number(window["used_usd"]),
                                         limitUSD: CodexUsageReader.number(window["limit_usd"])))
                continue
            }
            let (minutes, model) = claudeWindow(key)
            limits.append(UsageLimit(windowMinutes: minutes, usedPercent: max(0, used),
                                     resetsAt: date(window["resets_at"]), model: model))
        }
        return sorted(limits)
    }

    static func sorted(_ limits: [UsageLimit]) -> [UsageLimit] {
        limits.sorted {
            ($0.windowMinutes ?? .max, $0.name ?? "", $0.model ?? "") < ($1.windowMinutes ?? .max, $1.name ?? "", $1.model ?? "")
        }
    }

    /// `five_hour` → 300 minutes; `seven_day` → a week; `seven_day_opus` → a week, for Opus.
    static func claudeWindow(_ key: String) -> (minutes: Int?, model: String?) {
        let spans: [(prefix: String, minutes: Int)] = [("five_hour", 300), ("seven_day", 10080), ("one_day", 1440)]
        for span in spans where key.hasPrefix(span.prefix) {
            let rest = key.dropFirst(span.prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            return (span.minutes, rest.isEmpty ? nil : rest.replacingOccurrences(of: "_", with: " ").capitalized)
        }
        return (nil, key.replacingOccurrences(of: "_", with: " ").capitalized)
    }

    /// A reset time: seconds since 1970 (milliseconds if it's that large), or an ISO 8601 string.
    static func date(_ value: Any?) -> Date? {
        if let seconds = CodexUsageReader.number(value), seconds > 0 {
            return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
        }
        return (value as? String).flatMap(CodexUsageReader.parseTimestamp)
    }

    static func hasReplied(_ status: [String: Any]) -> Bool {
        let cost = (status["cost"] as? [String: Any])?["total_cost_usd"]
        return (CodexUsageReader.number(cost) ?? 0) > 0
    }

    // MARK: Saving

    private struct SavedUsage: Codable {
        var claudeCode: AIUsage?
    }

    private func save() {
        guard let storeURL, let data = try? JSONEncoder.store.encode(SavedUsage(claudeCode: claude)) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
