import Foundation
import PadDeckKit

/// Reads Codex's plan usage from its session logs.
///
/// Codex writes each session to `sessions/YYYY/MM/DD/rollout-*.jsonl` in its home folder (`$CODEX_HOME`, or
/// `~/.codex`). After each model response it appends a `token_count` event whose `rate_limits` hold the 5-hour
/// (`primary`) and weekly (`secondary`) windows, the numbers Codex's `/status` shows. Only those events are read, from
/// the end of the newest logs; the conversation itself is skipped. The log format belongs to Codex and isn't
/// documented, so anything unexpected is ignored rather than guessed at.
struct CodexUsageReader {
    static var defaultHome: URL {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    /// How many of the most recently written logs to look at. Codex sessions can run side by side, and the newest
    /// file isn't always the one with the newest report.
    static let logsToCheck = 4

    let sessionsFolder: URL
    private var cache: [String: (size: Int, modified: Date, usage: AIUsage?)] = [:]

    init(home: URL = CodexUsageReader.defaultHome) {
        sessionsFolder = home.appendingPathComponent("sessions", isDirectory: true)
    }

    /// The newest usage report in Codex's logs, or nil when there is none.
    mutating func read() -> AIUsage? {
        var reports: [AIUsage] = []
        var seen: [String: (size: Int, modified: Date, usage: AIUsage?)] = [:]
        for log in newestLogs() {
            let usage: AIUsage?
            if let cached = cache[log.url.path], cached.size == log.size, cached.modified == log.modified {
                usage = cached.usage
            } else {
                usage = Self.lastUsage(in: log.url, writtenAt: log.modified)
            }
            seen[log.url.path] = (log.size, log.modified, usage)
            if let usage { reports.append(usage) }
        }
        cache = seen
        return reports.max { $0.updatedAt < $1.updatedAt }
    }

    private struct LogFile {
        let url: URL
        let size: Int
        let modified: Date
    }

    private func newestLogs() -> [LogFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: sessionsFolder, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else { return [] }
        var logs: [LogFile] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate else { continue }
            logs.append(LogFile(url: url, size: values.fileSize ?? 0, modified: modified))
        }
        return Array(logs.sorted { $0.modified > $1.modified }.prefix(Self.logsToCheck))
    }

    /// The last usage report in a log. Reads backwards from the end in growing chunks, up to `maxBytes`.
    static func lastUsage(in url: URL, writtenAt: Date, maxBytes: Int = 8 << 20) -> AIUsage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        var chunk: UInt64 = 256 << 10
        while true {
            let length = min(chunk, size)
            guard (try? handle.seek(toOffset: size - length)) != nil,
                  let data = try? handle.read(upToCount: Int(length)) else { return nil }
            if let usage = lastUsage(inLines: data, startsMidLine: length < size, writtenAt: writtenAt) {
                return usage
            }
            if length == size || length >= UInt64(maxBytes) { return nil }
            chunk *= 4
        }
    }

    static func lastUsage(inLines data: Data, startsMidLine: Bool, writtenAt: Date) -> AIUsage? {
        var lines = data.split(separator: UInt8(ascii: "\n"))
        if startsMidLine, !lines.isEmpty { lines.removeFirst() }
        let marker = Data("\"token_count\"".utf8)
        for line in lines.reversed() where line.range(of: marker) != nil {
            if let usage = usage(fromLine: Data(line), writtenAt: writtenAt) { return usage }
        }
        return nil
    }

    /// Codex can report other limits, such as a smaller model's own, under other ids. Only the plan's general limit
    /// is shown.
    static let generalLimitID = "codex"

    static func usage(fromLine line: Data, writtenAt: Date) -> AIUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        if let id = limits["limit_id"] as? String, id != generalLimitID { return nil }
        let reportedAt = (object["timestamp"] as? String).flatMap(parseTimestamp) ?? writtenAt
        var windows: [UsageLimit] = []
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any], let used = number(window["used_percent"]) else {
                continue
            }
            var resetsAt: Date?
            if let at = number(window["resets_at"]) {
                resetsAt = Date(timeIntervalSince1970: at)
            } else if let seconds = number(window["resets_in_seconds"]) {
                resetsAt = reportedAt.addingTimeInterval(seconds)
            }
            windows.append(UsageLimit(windowMinutes: number(window["window_minutes"]).map { Int($0) },
                                      usedPercent: max(0, used), resetsAt: resetsAt))
        }
        guard !windows.isEmpty else { return nil }
        windows.sort { ($0.windowMinutes ?? .max) < ($1.windowMinutes ?? .max) }
        let plan = (limits["plan_type"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return AIUsage(tool: .codex, plan: plan, limits: windows, updatedAt: reportedAt)
    }

    static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
        return try? Date.ISO8601FormatStyle().parse(text)
    }

    /// A JSON number. JSON booleans also arrive as `NSNumber`, so they are turned away.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}
