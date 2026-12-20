#if os(macOS)
import AppKit
import PadDeckKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Look

/// The panel's colors (app.css), so the editor's preview looks like the iPad.
enum PanelColors {
    static let screen = Color(hex: "#0a0b0f")
    static let topBar = Color(hex: "#12141b")
    static let card = Color(hex: "#16181f")
    static let cardRaised = Color(hex: "#1d2029")

    static func button(_ name: String) -> Color {
        Color(hex: PanelButton.colors.first { $0.name == name }?.hex ?? "#3A3F4B")
    }

    /// The color of a widget's title on the panel, when it has one.
    static func accent(for kind: String) -> Color? {
        switch kind {
        case "cpu": Color(hex: "#4fd1ff")
        case "memory": Color(hex: "#a78bfa")
        case "gpu": Color(hex: "#34d399")
        case "network": Color(hex: "#60a5fa")
        case "disks": Color(hex: "#fbbf24")
        case "sessions", "aiUsage": Color(hex: "#f0a06b")
        case "nowPlaying", "volume": Color(hex: "#f472b6")
        case "timer": Color(hex: "#fbbf24")
        case "calendar": Color(hex: "#f87171")
        case "mail": Color(hex: "#818cf8")
        case "weather": Color(hex: "#4fd1ff")
        default: nil
        }
    }
}

extension Color {
    init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

/// An SF Symbol, or a square when this Mac doesn't have one by that name (the panel draws its own icons).
struct Symbol: View {
    let name: String

    var body: some View {
        Image(systemName: NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? "square.fill" : name)
    }
}

// MARK: Apps

/// Apps on this Mac, for "Open App" buttons.
@MainActor
enum Apps {
    /// Asks for an app in /Applications. Returns its bundle ID and name.
    static func choose() -> (bundleID: String, name: String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the app this button opens."
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return nil }
        return (bundleID, name(of: url))
    }

    /// The app's name and icon, if it's installed.
    static func info(_ bundleID: String) -> (name: String, icon: NSImage)? {
        guard !bundleID.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return (name(of: url), NSWorkspace.shared.icon(forFile: url.path))
    }

    private static func name(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// The person's shortcuts, from the `shortcuts` command, for "Run Shortcut" buttons.
enum ShortcutsList {
    static func load() async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                process.arguments = ["list"]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: [])
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let names = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                continuation.resume(returning: process.terminationStatus == 0
                    ? names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : [])
            }
        }
    }
}

// MARK: Keys

/// Key names as the agent reads them (Keyboard.swift), and how to show them.
enum KeyNames {
    /// The keys the agent knows by name, with their key codes.
    static let special: [(name: String, code: UInt16, label: String)] = [
        ("return", 0x24, "↩"), ("enter", 0x4C, "⌤"), ("tab", 0x30, "⇥"), ("space", 0x31, "Space"),
        ("delete", 0x33, "⌫"), ("escape", 0x35, "⎋"), ("forwarddelete", 0x75, "⌦"), ("home", 0x73, "↖"),
        ("end", 0x77, "↘"), ("pageup", 0x74, "⇞"), ("pagedown", 0x79, "⇟"), ("left", 0x7B, "←"), ("right", 0x7C, "→"),
        ("down", 0x7D, "↓"), ("up", 0x7E, "↑"), ("f1", 0x7A, "F1"), ("f2", 0x78, "F2"), ("f3", 0x63, "F3"),
        ("f4", 0x76, "F4"), ("f5", 0x60, "F5"), ("f6", 0x61, "F6"), ("f7", 0x62, "F7"), ("f8", 0x64, "F8"),
        ("f9", 0x65, "F9"), ("f10", 0x6D, "F10"), ("f11", 0x67, "F11"), ("f12", 0x6F, "F12"), ("f13", 0x69, "F13"),
        ("f14", 0x6B, "F14"), ("f15", 0x71, "F15"), ("f16", 0x6A, "F16"), ("f17", 0x40, "F17"), ("f18", 0x4F, "F18"),
        ("f19", 0x50, "F19"), ("f20", 0x5A, "F20"),
    ]

    /// Other names the agent accepts for the same keys.
    static let aliases = ["esc": "escape", "backspace": "delete"]

    static let modifierOrder: [KeyModifier] = [.control, .option, .shift, .command]

    /// Whether the agent can press this key: a name it knows, or one character.
    static func isValid(_ key: String) -> Bool {
        let key = key.lowercased()
        return key.count == 1 || special.contains { $0.name == key } || aliases[key] != nil
    }

    /// The key press as a combination, or nil for a key the agent can't press by name.
    static func combo(keyCode: UInt16, characters: String?, flags: NSEvent.ModifierFlags) -> KeyCombo? {
        var modifiers: [KeyModifier] = []
        if flags.contains(.control) { modifiers.append(.control) }
        if flags.contains(.option) { modifiers.append(.option) }
        if flags.contains(.shift) { modifiers.append(.shift) }
        if flags.contains(.command) { modifiers.append(.command) }
        if let special = special.first(where: { $0.code == keyCode }) {
            return KeyCombo(key: special.name, modifiers: modifiers)
        }
        guard let characters, characters.count == 1, !characters.contains(where: \.isWhitespace) else { return nil }
        return KeyCombo(key: characters.lowercased(), modifiers: modifiers)
    }

    /// "⇧⌘4", "⎋", "⌃↑".
    static func display(_ combo: KeyCombo) -> String {
        let key = combo.key.lowercased()
        let name = aliases[key] ?? key
        let label = special.first { $0.name == name }?.label ?? key.uppercased()
        let modifiers = modifierOrder.filter(combo.modifiers.contains).map(\.symbol).joined()
        return label.isEmpty ? "—" : modifiers + label
    }
}

/// Records the next key press as a combination.
struct KeyRecorder: View {
    @Binding var combo: KeyCombo
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? "Record Keys" : "Press the keys…") {
            if monitor == nil { start() } else { stop() }
        }
        .onDisappear { stop() }
    }

    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let recorded = KeyNames.combo(keyCode: event.keyCode, characters: event.characters(byApplyingModifiers: []),
                                          flags: event.modifierFlags.intersection(.deviceIndependentFlagsMask))
            MainActor.assumeIsolated {
                if let recorded { combo = recorded }
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
#endif
