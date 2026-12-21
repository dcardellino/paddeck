import AppKit
import PadDeckAgentCore
import PadDeckEditor
import PadDeckKit
import ServiceManagement
import SwiftUI

/// Runs the agent inside the menu-bar app and mirrors its state for the UI.
@MainActor
final class AgentController: ObservableObject {
    @Published private(set) var listeningPort: UInt16?
    @Published private(set) var problem: String?
    @Published private(set) var devices: [PairedDevice] = []
    @Published private(set) var connected: [String] = []
    /// A pairing link for the native iPad app.
    @Published private(set) var pairingLink: PairingLink?
    /// A pairing code for the web panel.
    @Published private(set) var webPairing: WebPairing?
    /// Where the web panel and its setup page are served, once they are.
    @Published private(set) var webPanel: (panel: URL, setup: URL)?
    @Published private(set) var webProblem: String?
    /// Set as soon as pairing is asked for, before the agent has a code ready.
    @Published private(set) var pairingRequested = false
    @Published private(set) var justPaired: PairedDevice?
    @Published private(set) var hookStatus: HookInstaller.Status = .notInstalled
    @Published private(set) var accessibilityGranted = AccessibilityPermission.isGranted
    @Published private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @Published var allowShellActions: Bool {
        didSet { agent?.setAllowShellActions(allowShellActions) }
    }
    @Published var message: String?
    /// The Google connection, once the agent reported it. Nil when Google is turned off.
    @Published private(set) var googleStatus: GoogleStatus?
    /// What went wrong with choosing the OAuth client or signing in.
    @Published var googleMessage: String?

    let agent: Agent?

    /// The screen editor reads and saves the panel's screens through the agent, which tells open iPads. It works
    /// even when another agent (in a terminal) has the ports: that one notices the saved file.
    var screenStorage: ScreenStorage? {
        guard let layouts = agent?.layouts else { return nil }
        return ScreenStorage(
            load: {
                // The file may have been changed by hand while nothing watched it.
                layouts.reload()
                let current = layouts.current
                return ScreenStorage.Loaded(layout: layouts.layout(), isCustom: current.isCustom, problem: current.problem)
            },
            save: { try layouts.save($0) },
            reset: {
                try layouts.reset()
                return ScreenStorage.Loaded(layout: layouts.layout(), isCustom: false)
            })
    }
    /// The calendars a Calendar widget can show, for the screen editor. `setUpGoogle` opens the Google window.
    func calendarProvider(setUpGoogle: @escaping @MainActor () -> Void) -> CalendarProvider? {
        guard let agent else { return nil }
        return CalendarProvider(list: { await agent.calendarChoices() },
                                requestMacAccess: { _ = await agent.requestMacCalendarAccess() },
                                setUpGoogle: setUpGoogle)
    }
    let machineName: String

    init() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        var startError: String?
        let agent: Agent?
        do {
            agent = try Agent(options: Agent.Options(version: version))
        } catch {
            agent = nil
            startError = "PadDeck couldn't start: \(error.localizedDescription)"
        }
        self.agent = agent
        machineName = agent?.machine.computerName ?? Host.current().localizedName ?? "This Mac"
        allowShellActions = agent?.store.config.allowShellActions ?? false
        problem = startError
        guard let agent else { return }
        devices = agent.store.config.devices
        hookStatus = agent.hookInstaller.status()
        agent.onEvent = { [weak self] event in
            // The main queue keeps events in order (a connect before its disconnect); separate Tasks needn't.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(event) }
            }
        }
        agent.start()
    }

    private func handle(_ event: AgentEvent) {
        switch event {
        case .listening(let port):
            listeningPort = port
            problem = nil
        case .listenerFailed(let text):
            problem = text
        case .waitingForFirstPairing:
            listeningPort = nil
        case .clientConnected(let device):
            connected.append(device)
        case .clientDisconnected(let device, _):
            if let index = connected.firstIndex(of: device) { connected.remove(at: index) }
        case .pairingOffer(let link):
            pairingLink = link
            pairingRequested = true
            justPaired = nil
        case .webPairingOffer(let pairing):
            webPairing = pairing
            pairingRequested = true
            justPaired = nil
        case .pairingEnded(let paired):
            // Paired, cancelled or expired. (Starting again ends the old offer first, then sends a new one.)
            pairingLink = nil
            webPairing = nil
            pairingRequested = false
            justPaired = paired
        case .webPanelReady(let panel, let setup):
            webPanel = (panel, setup)
            webProblem = nil
        case .webPanelFailed(let text):
            webProblem = text
        case .devicesChanged(let list):
            devices = list
        case .googleChanged(let status):
            googleStatus = status
        case .log:
            break
        }
    }

    // MARK: Commands

    /// Opens pairing: a code for the web panel in Safari, or a QR code for the native app's scanner.
    func startPairing(_ kind: PairingKind = .web) {
        justPaired = nil
        pairingRequested = true
        agent?.startPairing(kind)
    }

    func cancelPairing() {
        pairingRequested = false
        agent?.cancelPairing()
    }

    func revoke(_ device: PairedDevice) {
        agent?.revoke(deviceID: device.id)
    }

    func refreshStatus() {
        accessibilityGranted = AccessibilityPermission.isGranted
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        if let agent { hookStatus = agent.hookInstaller.status() }
    }

    func requestAccessibility() {
        AccessibilityPermission.request()
    }

    func setHooksInstalled(_ install: Bool) {
        guard let agent else { return }
        do {
            if install {
                let backup = try agent.hookInstaller.install()
                let saved = backup.map { " Your previous settings are saved as \($0.lastPathComponent)." } ?? ""
                message = "Hooks installed. New Claude Code sessions report to PadDeck, and its status line sends plan "
                    + "usage (your own status line still shows).\(saved)"
            } else {
                try agent.hookInstaller.uninstall()
                message = "Hooks removed, and your status line is back as it was."
            }
        } catch {
            message = error.localizedDescription
        }
        hookStatus = agent.hookInstaller.status()
        agent.claudeHooksChanged()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = "Couldn't change Launch at Login: \(error.localizedDescription)"
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Google

    /// Reads the OAuth client file downloaded from Google Cloud.
    func chooseGoogleClient(file: URL) {
        googleMessage = nil
        do {
            saveGoogleClient(try GoogleClient(downloaded: try Data(contentsOf: file)))
        } catch let error as GoogleError {
            googleMessage = error.localizedDescription
        } catch {
            googleMessage = "PadDeck can't read that file: \(error.localizedDescription)"
        }
    }

    func setGoogleClient(id: String, secret: String) {
        googleMessage = nil
        do {
            let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            saveGoogleClient(try GoogleClient(id: id, secret: secret.isEmpty ? nil : secret))
        } catch {
            googleMessage = error.localizedDescription
        }
    }

    private func saveGoogleClient(_ client: GoogleClient) {
        guard let google = agent?.google else { return }
        Task {
            do {
                try await google.setClient(client)
            } catch {
                googleMessage = "PadDeck couldn't save the client: \(error.localizedDescription)"
            }
        }
    }

    /// Opens Google's sign-in in the browser and waits for it.
    func connectGoogle() {
        guard let google = agent?.google else { return }
        googleMessage = nil
        Task {
            do {
                _ = try await google.signIn { url in
                    DispatchQueue.main.async { _ = NSWorkspace.shared.open(url) }
                }
                // Back from the browser.
                NSApp.activate(ignoringOtherApps: true)
            } catch GoogleError.cancelled {
                // Cancelled here; nothing to say.
            } catch {
                googleMessage = error.localizedDescription
            }
        }
    }

    func cancelGoogleSignIn() {
        guard let google = agent?.google else { return }
        Task { await google.cancelSignIn() }
    }

    func disconnectGoogle() {
        guard let google = agent?.google else { return }
        googleMessage = nil
        Task {
            do {
                try await google.disconnect()
            } catch {
                googleMessage = "PadDeck couldn't sign out: \(error.localizedDescription)"
            }
        }
    }

    func quit() {
        agent?.stop()
        NSApp.terminate(nil)
    }
}
