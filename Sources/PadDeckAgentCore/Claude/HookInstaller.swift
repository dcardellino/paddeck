import Foundation

/// Adds PadDeck's hooks to Claude Code's user settings, and removes them again.
///
/// Every hook posts the event to the agent's loopback port. If the agent isn't running the post fails quietly and
/// Claude Code carries on as usual. Other hooks in the file are left alone, and the file is backed up first.
///
/// Claude Code tells only its status line how much of the plan's usage limits is used, so the installer also sets a
/// status line command. It sends the status line's input to the agent, then runs the user's own status line command,
/// if there is one, with the same input: the status line looks as before. Uninstalling puts the user's command back.
public struct HookInstaller: Sendable {
    public enum Status: String, Sendable, CustomStringConvertible {
        case installed, notInstalled = "not installed", outdated = "installed, but needs updating"
        public var description: String { rawValue }
    }

    /// What's installed: the event hooks, and the status line command that reports plan usage.
    public struct Installation: Sendable, Equatable {
        public var hooks: Status
        public var statusLine: Status

        public var overall: Status {
            if hooks == .installed && statusLine == .installed { return .installed }
            if hooks == .notInstalled && statusLine == .notInstalled { return .notInstalled }
            return .outdated
        }
    }

    public enum InstallError: Error, LocalizedError {
        case unreadableSettings(String)
        case unrecognizedStatusLine(String)

        public var errorDescription: String? {
            switch self {
            case .unreadableSettings(let path):
                "\(path) is not valid JSON. Fix or move it, then try again."
            case .unrecognizedStatusLine(let path):
                "The status line command in \(path) mentions PadDeck but has been changed, so PadDeck can't tell "
                    + "which part is yours. Set \"statusLine\" back to your own command, then try again."
            }
        }
    }

    public static var defaultSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    /// Events PadDeck listens to, with the hook timeout in seconds. SessionEnd hooks share a short budget, so that
    /// one stays brief. Only long-established event names are used, so older Claude Code versions accept the file.
    var events: [(name: String, timeout: Int)] {
        [("SessionStart", 5), ("SessionEnd", 2), ("UserPromptSubmit", 5), ("PreToolUse", 5), ("PostToolUse", 5),
         ("Notification", 5), ("Stop", 5), ("PermissionRequest", Int(permissionWait) + 15)]
    }

    static let secretHeader = "X-PadDeck-Secret"

    public let port: UInt16
    public let secret: String
    public let permissionWait: TimeInterval
    public let settingsURL: URL

    public init(port: UInt16, secret: String, permissionWait: TimeInterval,
                settingsURL: URL = HookInstaller.defaultSettingsURL) {
        self.port = port
        self.secret = secret
        self.permissionWait = permissionWait
        self.settingsURL = settingsURL
    }

    var endpoint: String { "http://127.0.0.1:\(port)\(ClaudeBridge.hookPath)" }
    var statusEndpoint: String { "http://127.0.0.1:\(port)\(ClaudeBridge.statusPath)" }

    /// A command hook: curl ships with macOS, and `|| true` keeps Claude Code going when the agent is off.
    func hook(event: String, timeout: Int) -> [String: Any] {
        let output = event == "PermissionRequest" ? "" : " >/dev/null"
        let command = "/usr/bin/curl -s --max-time \(max(1, timeout - 1)) -H 'Content-Type: application/json' "
            + "-H '\(Self.secretHeader): \(secret)' --data-binary @- \(endpoint)\(output) 2>/dev/null || true"
        return ["type": "command", "command": command, "timeout": timeout]
    }

    /// True for hooks that any PadDeck install wrote, whatever its port or secret.
    static func isPadDeckHook(_ hook: [String: Any]) -> Bool {
        if let command = hook["command"] as? String, command.contains(secretHeader) { return true }
        if let headers = hook["headers"] as? [String: Any], headers[secretHeader] != nil { return true }
        return false
    }

    public func status() -> Status { installation().overall }

    public func installation() -> Installation {
        guard let settings = try? readSettings() else { return Installation(hooks: .notInstalled, statusLine: .notInstalled) }
        return Installation(hooks: hookStatus(settings), statusLine: statusLineStatus(settings))
    }

    private func hookStatus(_ settings: [String: Any]) -> Status {
        guard let hooks = settings["hooks"] as? [String: Any] else { return .notInstalled }
        var found = 0
        var current = 0
        for (event, timeout) in events {
            let groups = hooks[event] as? [[String: Any]] ?? []
            let ours = groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.filter(Self.isPadDeckHook)
            if !ours.isEmpty { found += 1 }
            let expected = hook(event: event, timeout: timeout)["command"] as? String
            if ours.contains(where: { $0["command"] as? String == expected }) { current += 1 }
        }
        if current == events.count { return .installed }
        return found == 0 ? .notInstalled : .outdated
    }

    private func statusLineStatus(_ settings: [String: Any]) -> Status {
        guard let command = (settings["statusLine"] as? [String: Any])?["command"] as? String else { return .notInstalled }
        switch Self.parseStatusLine(command) {
        case .padDeck(let original): return command == statusLineCommand(wrapping: original) ? .installed : .outdated
        case .changed: return .outdated
        case .foreign: return .notInstalled
        }
    }

    /// Installs (or refreshes) the hooks and the status line. Returns the backup's location when a settings file
    /// existed.
    @discardableResult
    public func install() throws -> URL? {
        var settings = try readSettings() ?? [:]
        var statusLine = settings["statusLine"] as? [String: Any] ?? [:]
        let original: String?
        switch (statusLine["command"] as? String).map(Self.parseStatusLine) {
        case .padDeck(let previous): original = previous
        case .foreign(let command): original = command
        case .changed: throw InstallError.unrecognizedStatusLine(settingsURL.path)
        case nil: original = nil
        }
        let backup = try backUp()
        var hooks = Self.removingPadDeckHooks(from: settings["hooks"] as? [String: Any] ?? [:])
        for (event, timeout) in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.append(["hooks": [hook(event: event, timeout: timeout)]])
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        statusLine["type"] = "command"
        statusLine["command"] = statusLineCommand(wrapping: original)
        settings["statusLine"] = statusLine
        try write(settings)
        return backup
    }

    public func uninstall() throws {
        guard var settings = try readSettings() else { return }
        var statusLine = settings["statusLine"] as? [String: Any]
        if let command = statusLine?["command"] as? String {
            switch Self.parseStatusLine(command) {
            case .padDeck(let original?): statusLine?["command"] = original
            case .padDeck(nil): statusLine = nil
            case .changed: throw InstallError.unrecognizedStatusLine(settingsURL.path)
            case .foreign: break
            }
        }
        _ = try backUp()
        let hooks = Self.removingPadDeckHooks(from: settings["hooks"] as? [String: Any] ?? [:])
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        settings["statusLine"] = statusLine
        try write(settings)
    }

    // MARK: Status line

    /// The curl call that hands the status line's input to the agent. It gives up after a second, so a stuck agent
    /// can't hold up the status line for long, and says nothing when the agent isn't running.
    private var statusReport: String {
        "/usr/bin/curl -s --max-time 1 -H 'Content-Type: application/json' -H '\(Self.secretHeader): \(secret)' "
            + "--data-binary @- \(statusEndpoint) >/dev/null 2>&1"
    }

    /// Keeps the input byte for byte: `$(…)` drops trailing newlines, so a dot goes after them and comes off again.
    private static let keepInput = #"paddeck_in=$(cat; echo .); paddeck_in=${paddeck_in%.}; printf '%s' "$paddeck_in" | "#
    private static let passInput = #"; printf '%s' "$paddeck_in" | eval "#

    /// The status line command. Without a command of the user's, it prints nothing, like having no status line. With
    /// one, the user's command gets the same input afterwards and its output is what Claude Code shows. `eval` runs
    /// it in the same shell Claude Code would have, so pipes, `&&` and comments in it work as before.
    func statusLineCommand(wrapping original: String?) -> String {
        guard let original, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return statusReport + " || true"
        }
        return Self.keepInput + statusReport + Self.passInput + Self.shellQuoted(original)
    }

    enum ParsedStatusLine: Equatable {
        /// Not PadDeck's: the user's own command.
        case foreign(String)
        /// PadDeck's, wrapping the user's command if there was one.
        case padDeck(original: String?)
        /// Mentions PadDeck, but not in a shape PadDeck wrote.
        case changed
    }

    static func parseStatusLine(_ command: String) -> ParsedStatusLine {
        guard command.contains(secretHeader) else { return .foreign(command) }
        let report = #"^/usr/bin/curl -s --max-time 1 -H 'Content-Type: application/json' -H 'X-PadDeck-Secret: [^']*' "#
            + #"--data-binary @- http://127\.0\.0\.1:[0-9]+/hooks/claude/status >/dev/null 2>&1"#
        if command.range(of: report + #" \|\| true$"#, options: .regularExpression) != nil {
            return .padDeck(original: nil)
        }
        let body = String(command.dropFirst(keepInput.count))
        guard command.hasPrefix(keepInput), let match = body.range(of: report, options: .regularExpression),
              body[match.upperBound...].hasPrefix(passInput),
              let original = shellUnquoted(String(body[match.upperBound...].dropFirst(passInput.count))) else {
            return .changed
        }
        return .padDeck(original: original)
    }

    /// Single-quotes text for the shell: the only character that needs care inside single quotes is the quote.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    static func shellUnquoted(_ quoted: String) -> String? {
        guard quoted.count >= 2, quoted.hasPrefix("'"), quoted.hasSuffix("'") else { return nil }
        let text = String(quoted.dropFirst().dropLast()).replacingOccurrences(of: #"'\''"#, with: "'")
        return shellQuoted(text) == quoted ? text : nil
    }

    static func removingPadDeckHooks(from hooks: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else {
                result[event] = value
                continue
            }
            let kept = groups.compactMap { group -> [String: Any]? in
                guard let entries = group["hooks"] as? [[String: Any]] else { return group }
                let remaining = entries.filter { !isPadDeckHook($0) }
                if remaining.isEmpty { return nil }
                var copy = group
                copy["hooks"] = remaining
                return copy
            }
            if !kept.isEmpty { result[event] = kept }
        }
        return result
    }

    private func readSettings() throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsURL) else { return nil }
        if data.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InstallError.unreadableSettings(settingsURL.path)
        }
        return object
    }

    /// Copies the settings file next to itself and keeps the five newest PadDeck backups.
    private func backUp() throws -> URL? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: settingsURL.path) else { return nil }
        let folder = settingsURL.deletingLastPathComponent()
        let prefix = "settings.json.paddeck-backup-"
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var backup = folder.appendingPathComponent(prefix + stamp)
        var counter = 2
        while manager.fileExists(atPath: backup.path) {
            backup = folder.appendingPathComponent("\(prefix)\(stamp)-\(counter)")
            counter += 1
        }
        try manager.copyItem(at: settingsURL, to: backup)
        let old = ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }.sorted().dropLast(5)
        for name in old { try? manager.removeItem(at: folder.appendingPathComponent(name)) }
        return backup
    }

    private func write(_ settings: [String: Any]) throws {
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: settings,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsURL, options: .atomic)
    }
}
