import AppKit
import Foundation
import PadDeckKit

enum ActionError: Error, LocalizedError {
    case needsAccessibility
    case shellDisabled
    case message(String)

    var errorDescription: String? {
        switch self {
        case .needsAccessibility:
            "Allow PadDeck in System Settings › Privacy & Security › Accessibility to send keys."
        case .shellDisabled:
            "Shell commands are turned off on the Mac. Turn them on in the PadDeck agent's settings."
        case .message(let text):
            text
        }
    }
}

/// Runs deck actions. Work that touches AppKit or AppleScript runs on the main thread.
final class ActionRunner: @unchecked Sendable {
    typealias Completion = @Sendable (_ ok: Bool, _ message: String?) -> Void

    private let allowShell: @Sendable () -> Bool
    private let media: MediaMonitor?
    private let workQueue = DispatchQueue(label: "dev.paddeck.agent.actions", attributes: .concurrent)
    /// Input volume before a "mute" on devices without a mute control.
    private var savedInputVolume: Double?

    init(allowShell: @escaping @Sendable () -> Bool, media: MediaMonitor?) {
        self.allowShell = allowShell
        self.media = media
    }

    func run(_ action: DeckAction, completion: @escaping Completion) {
        switch action {
        case .openURL(let string):
            onMain(completion) {
                guard let url = URL(string: string), let scheme = url.scheme, !scheme.isEmpty else {
                    throw ActionError.message("“\(string)” is not a valid URL.")
                }
                guard NSWorkspace.shared.open(url) else { throw ActionError.message("macOS could not open \(string).") }
                return nil
            }

        case .openApp(let bundleID):
            DispatchQueue.main.async {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                    completion(false, "No app with the identifier \(bundleID) is installed.")
                    return
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                    completion(error == nil, error?.localizedDescription)
                }
            }

        case .runShortcut(let name):
            runProcess("/usr/bin/shortcuts", ["run", name], timeout: 120, completion: completion)

        case .keystroke(let combo):
            onMain(completion) {
                try Keyboard.post(combo)
                return nil
            }

        case .media(let command):
            onMain(completion) { [media] in
                // Media keys reach any player; without Accessibility, fall back to AppleScript for Music and Spotify.
                if Keyboard.isTrusted {
                    switch command {
                    case .playPause: try Keyboard.post(.play)
                    case .next: try Keyboard.post(.next)
                    case .previous: try Keyboard.post(.previous)
                    }
                    return nil
                }
                guard let media, media.control(command) else {
                    throw ActionError.needsAccessibility
                }
                return nil
            }

        case .volume(let command):
            onWork(completion) {
                guard let device = AudioControl.defaultDevice(input: false) else {
                    throw ActionError.message("No audio output device.")
                }
                switch command {
                case .up, .down:
                    guard let current = AudioControl.volume(of: device, input: false) else {
                        throw ActionError.message("This output device has no volume control.")
                    }
                    let step = 1.0 / 16
                    AudioControl.setVolume(command == .up ? current + step : current - step, of: device, input: false)
                    if command == .up { AudioControl.setMuted(false, device, input: false) }
                case .toggleMute:
                    let muted = AudioControl.isMuted(device, input: false) ?? false
                    guard AudioControl.setMuted(!muted, device, input: false) else {
                        throw ActionError.message("This output device can't be muted.")
                    }
                case .set(let level):
                    guard AudioControl.setVolume(level, of: device, input: false) else {
                        throw ActionError.message("This output device has no volume control.")
                    }
                    AudioControl.setMuted(level <= 0, device, input: false)
                }
                return nil
            }

        case .toggleMicMute:
            onWork(completion) { [self] in
                guard let device = AudioControl.defaultDevice(input: true) else {
                    throw ActionError.message("No microphone.")
                }
                if let muted = AudioControl.isMuted(device, input: true),
                   AudioControl.setMuted(!muted, device, input: true) {
                    return muted ? "Microphone on" : "Microphone muted"
                }
                // No mute control: drop the input volume to zero and back.
                guard let volume = AudioControl.volume(of: device, input: true) else {
                    throw ActionError.message("This microphone can't be muted.")
                }
                if volume > 0 {
                    savedInputVolume = volume
                    AudioControl.setVolume(0, of: device, input: true)
                    return "Microphone muted"
                }
                AudioControl.setVolume(savedInputVolume ?? 0.75, of: device, input: true)
                return "Microphone on"
            }

        case .system(let command):
            switch command {
            case .sleepDisplay:
                runProcess("/usr/bin/pmset", ["displaysleepnow"], timeout: 10, completion: completion)
            case .lockScreen:
                onMain(completion) {
                    if Self.lockScreenWithLoginFramework() { return nil }
                    try Keyboard.post(KeyCombo(key: "q", modifiers: [.control, .command]))
                    return nil
                }
            }

        case .shell(let command):
            guard allowShell() else {
                completion(false, ActionError.shellDisabled.localizedDescription)
                return
            }
            runProcess("/bin/zsh", ["-lc", command], timeout: 60, completion: completion)
        }
    }

    // MARK: Helpers

    private func onMain(_ completion: @escaping Completion, _ body: @escaping @MainActor () throws -> String?) {
        Task { @MainActor in
            do { completion(true, try body()) } catch { completion(false, error.localizedDescription) }
        }
    }

    private func onWork(_ completion: @escaping Completion, _ body: @escaping @Sendable () throws -> String?) {
        workQueue.async {
            do { completion(true, try body()) } catch { completion(false, error.localizedDescription) }
        }
    }

    /// Runs a program, ending it after `timeout`. Returns the first part of its output.
    private func runProcess(_ path: String, _ arguments: [String], timeout: TimeInterval, completion: @escaping Completion) {
        workQueue.async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                completion(false, error.localizedDescription)
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: self.workQueue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { if process.isRunning { process.terminate() } }
            timer.resume()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timer.cancel()
            let text = String(decoding: data.prefix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationReason == .uncaughtSignal {
                completion(false, "Stopped after \(Int(timeout)) s.")
            } else if process.terminationStatus == 0 {
                completion(true, text.isEmpty ? nil : text)
            } else {
                completion(false, text.isEmpty ? "Exited with status \(process.terminationStatus)." : text)
            }
        }
    }

    /// `SACLockScreenImmediate` from the private login framework locks without needing Accessibility.
    @MainActor
    private static func lockScreenWithLoginFramework() -> Bool {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let handle = dlopen(path, RTLD_NOW), let symbol = dlsym(handle, "SACLockScreenImmediate") else {
            return false
        }
        typealias LockFunction = @convention(c) () -> Int32
        return unsafeBitCast(symbol, to: LockFunction.self)() == 0
    }
}
