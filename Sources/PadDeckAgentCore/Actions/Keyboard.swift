import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import PadDeckKit

/// Whether the agent may post key presses and media keys (System Settings › Privacy & Security › Accessibility).
public enum AccessibilityPermission {
    public static var isGranted: Bool { Keyboard.isTrusted }

    /// Shows macOS's Accessibility prompt, which leads to System Settings.
    public static func request() { Keyboard.requestTrust() }
}

/// Synthesizes key presses. Posting events needs the Accessibility permission. Call on the main thread
/// (the keyboard-layout APIs expect it).
enum Keyboard {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Opens the Accessibility prompt (once per app; later calls only check).
    static func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private static let specialKeys: [String: CGKeyCode] = [
        "return": 0x24, "enter": 0x4C, "tab": 0x30, "space": 0x31, "delete": 0x33, "backspace": 0x33,
        "escape": 0x35, "esc": 0x35, "forwarddelete": 0x75, "home": 0x73, "end": 0x77, "pageup": 0x74,
        "pagedown": 0x79, "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64,
        "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F, "f13": 0x69, "f14": 0x6B, "f15": 0x71,
        "f16": 0x6A, "f17": 0x40, "f18": 0x4F, "f19": 0x50, "f20": 0x5A,
    ]

    /// US ANSI positions, used when the current layout has no key for a character.
    private static let ansiKeys: [Character: CGKeyCode] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07, "c": 0x08,
        "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12,
        "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18, "9": 0x19, "7": 0x1A, "-": 0x1B,
        "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20, "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25,
        "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29, "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E,
        ".": 0x2F, "`": 0x32,
    ]

    /// The key code that types `name` in the current keyboard layout, so ⌘Z stays ⌘Z on a German keyboard.
    static func keyCode(for name: String) -> CGKeyCode? {
        let lower = name.lowercased()
        if let special = specialKeys[lower] { return special }
        guard lower.count == 1, let character = lower.first else { return nil }
        return currentLayoutKeys()[character] ?? ansiKeys[character]
    }

    private static func currentLayoutKeys() -> [Character: CGKeyCode] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var keys: [Character: CGKeyCode] = [:]
        layoutData.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var deadKeyState: UInt32 = 0
                var characters = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count,
                                            &length, &characters)
                guard status == noErr, length == 1, let scalar = Unicode.Scalar(characters[0]),
                      let character = String(Character(scalar)).lowercased().first else { continue }
                if keys[character] == nil { keys[character] = CGKeyCode(code) }
            }
        }
        return keys
    }

    static func post(_ combo: KeyCombo) throws {
        guard isTrusted else { throw ActionError.needsAccessibility }
        guard let code = keyCode(for: combo.key) else { throw ActionError.message("Unknown key “\(combo.key)”.") }
        var flags = CGEventFlags()
        for modifier in combo.modifiers {
            switch modifier {
            case .command: flags.insert(.maskCommand)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            case .shift: flags.insert(.maskShift)
            case .function: flags.insert(.maskSecondaryFn)
            }
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    enum MediaKey: Int32 {
        case soundUp = 0, soundDown = 1, mute = 7, play = 16, next = 17, previous = 18
    }

    /// Presses a hardware media key, which controls whichever app owns Now Playing.
    static func post(_ key: MediaKey) throws {
        guard isTrusted else { throw ActionError.needsAccessibility }
        for isDown in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0xA00 : 0xB00)
            let data1 = Int((key.rawValue << 16) | ((isDown ? 0xA : 0xB) << 8))
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
