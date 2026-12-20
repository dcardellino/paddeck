import Foundation

/// Something a deck button makes the Mac do. Stored in the iPad's layouts, so keep existing cases and labels stable.
public enum DeckAction: Codable, Sendable, Hashable {
    case openURL(url: String)
    case openApp(bundleID: String)
    case runShortcut(name: String)
    case keystroke(combo: KeyCombo)
    case media(command: MediaCommand)
    case volume(command: VolumeCommand)
    case toggleMicMute
    case system(command: SystemCommand)
    /// Runs with `/bin/zsh -lc`. Refused unless shell actions are enabled on the Mac.
    case shell(command: String)

    /// A short description for editors and error messages.
    public var summary: String {
        switch self {
        case .openURL(let url): "Open \(url)"
        case .openApp(let bundleID): "Open \(bundleID)"
        case .runShortcut(let name): "Run shortcut “\(name)”"
        case .keystroke(let combo): "Press \(combo.displayString)"
        case .media(let command): command.displayName
        case .volume(let command): command.displayName
        case .toggleMicMute: "Toggle microphone mute"
        case .system(let command): command.displayName
        case .shell(let command): "Run \(command)"
        }
    }
}

public enum KeyModifier: String, Codable, Sendable, Hashable, CaseIterable {
    case control, option, shift, command, function

    public var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        case .function: "fn"
        }
    }
}

public struct KeyCombo: Codable, Sendable, Hashable {
    /// A key name: a letter or digit, `space`, `return`, `tab`, `escape`, `delete`, `up`, `f5`, ...
    public var key: String
    public var modifiers: [KeyModifier]

    public init(key: String, modifiers: [KeyModifier] = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public var displayString: String {
        let ordered = KeyModifier.allCases.filter(modifiers.contains)
        return ordered.map(\.symbol).joined() + key.uppercased()
    }
}

public enum MediaCommand: String, Codable, Sendable, Hashable {
    case playPause, next, previous

    public var displayName: String {
        switch self {
        case .playPause: "Play/Pause"
        case .next: "Next track"
        case .previous: "Previous track"
        }
    }
}

public enum VolumeCommand: Codable, Sendable, Hashable {
    case up, down, toggleMute
    case set(level: Double)

    public var displayName: String {
        switch self {
        case .up: "Volume up"
        case .down: "Volume down"
        case .toggleMute: "Toggle mute"
        case .set(let level): "Set volume to \(Int((level * 100).rounded())) %"
        }
    }
}

public enum SystemCommand: String, Codable, Sendable, Hashable {
    case lockScreen, sleepDisplay

    public var displayName: String {
        switch self {
        case .lockScreen: "Lock screen"
        case .sleepDisplay: "Sleep display"
        }
    }
}

public struct ActionRequest: Codable, Sendable, Equatable {
    /// Chosen by the iPad to match the result.
    public var id: UInt64
    public var action: DeckAction

    public init(id: UInt64, action: DeckAction) {
        self.id = id
        self.action = action
    }
}

public struct ActionResult: Codable, Sendable, Equatable {
    public var id: UInt64
    public var ok: Bool
    /// Why it failed, or output worth showing.
    public var message: String?

    public init(id: UInt64, ok: Bool, message: String? = nil) {
        self.id = id
        self.ok = ok
        self.message = message
    }
}
