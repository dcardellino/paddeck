import Foundation
import PadDeckAgentCore
import PadDeckKit

// The command-line agent: the same engine as the menu-bar app, for development and headless Macs.

let usage = """
paddeck-agent: lets a paired iPad show this Mac's stats, sessions and media, and run its buttons.

Usage:
  paddeck-agent [run] [--pair | --pair-app] [--hosts A,B] [--config FILE] [--no-media] [--no-claude] [--no-web]
                [--web-root DIR] [--codex-home DIR | --no-codex] [--no-calendar] [--no-google]
  paddeck-agent devices [--config FILE]
  paddeck-agent revoke DEVICE-ID [--config FILE]
  paddeck-agent hooks install|uninstall|status [--settings FILE] [--config FILE]
  paddeck-agent certificate [--config FILE]
  paddeck-agent google status | client FILE | connect [--client FILE] | disconnect [--config FILE]

The iPad opens PadDeck in Safari: `--pair` (or typing `p` while running) shows a QR code and a code for it.
`--pair-app` pairs the native iPad app instead. While running: `p` pair, `a` pair the app, `d` devices, `q` quit.
--hosts replaces the addresses offered to the iPad (e.g. 127.0.0.1 for the iOS simulator).
`certificate` prints the agent's certificate authority (PEM), which the iPad trusts for the web panel.
`hooks install` connects Claude Code: its sessions, permission prompts and plan usage (through its status line,
which keeps showing what it showed before). Codex's plan usage is read from its session logs in $CODEX_HOME or
~/.codex; --codex-home reads another folder, --no-codex leaves Codex out.
`google` connects Gmail and Google Calendar (read-only) for the panel's mail and calendar widgets: `client` saves the
OAuth client file you downloaded from Google Cloud (type "Desktop app"), `connect` signs in through the browser,
`disconnect` signs out at Google. A running agent picks up the change within seconds. --no-google leaves Google out,
and --no-calendar this Mac's calendars.
"""

var arguments = Array(CommandLine.arguments.dropFirst())

@MainActor func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}

@MainActor func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("paddeck-agent: \(message)\n".utf8))
    exit(1)
}

let configURL = option("--config").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? AgentStore.defaultURL
let command = arguments.first.flatMap { $0.hasPrefix("-") ? nil : $0 } ?? "run"
if arguments.first == command { arguments.removeFirst() }

func timestamp() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter.string(from: Date())
}

func log(_ text: String) {
    print("[\(timestamp())] \(text)")
    fflush(stdout)
}

/// The last line logged about something, so it's logged only when it changes.
final class LastLine: @unchecked Sendable {
    private let lock = NSLock()
    private var line: String?

    /// Returns whether `line` is new.
    func replace(with line: String) -> Bool {
        lock.withLock {
            defer { self.line = line }
            return line != self.line
        }
    }
}

/// One line about the Google connection, or nil when there's nothing to say.
func googleSummary(_ status: GoogleStatus) -> String? {
    guard let account = status.account, !status.signingIn else { return nil }
    if status.mail == .signInAgain || status.calendar == .signInAgain {
        return "⚠️  Google (\(account)): \(status.problem ?? "sign in again.") Run `paddeck-agent google connect`."
    }
    if let problem = status.problem { return "⚠️  Google (\(account)): \(problem)" }
    return "Google: Gmail and Google Calendar for \(account)."
}

switch command {
case "help", "--help", "-h":
    print(usage)

case "devices":
    let store = (try? AgentStore(url: configURL)) ?? { fail("Can't read \(configURL.path)") }()
    let devices = store.config.devices
    if devices.isEmpty { print("No paired iPads.") }
    for device in devices {
        let seen = device.lastSeen.map { "last seen \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "never connected"
        print("\(device.id)  \(device.name) (\(device.model)), \(seen)")
    }

case "revoke":
    guard let id = arguments.first else { fail("Give the device id from `paddeck-agent devices`.") }
    let store = (try? AgentStore(url: configURL)) ?? { fail("Can't read \(configURL.path)") }()
    guard store.config.devices.contains(where: { $0.id == id }) else { fail("No paired device with id \(id).") }
    do {
        try store.update { $0.devices.removeAll { $0.id == id } }
    } catch {
        fail("Couldn't save: \(error.localizedDescription)")
    }
    print("Unpaired \(id). A running agent picks this up after a restart.")

case "hooks":
    let store = (try? AgentStore(url: configURL)) ?? { fail("Can't read \(configURL.path)") }()
    let subcommand = arguments.first ?? "status"
    let settings = option("--settings").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    let installer = HookInstaller(port: store.config.hookPort, secret: store.config.hookSecret,
                                  permissionWait: TimeInterval(max(10, store.config.permissionWaitSeconds)),
                                  settingsURL: settings ?? HookInstaller.defaultSettingsURL)
    do {
        switch subcommand {
        case "install":
            let backup = try installer.install()
            print("Installed PadDeck hooks in \(installer.settingsURL.path).")
            if let backup { print("Backup of the previous file: \(backup.path)") }
            print("Claude Code sessions started from now on will report to PadDeck.")
            print("Its status line now also sends plan usage to PadDeck. If you had a status line command, it still runs "
                + "and shows the same; `hooks uninstall` puts it back as it was.")
        case "uninstall":
            try installer.uninstall()
            print("Removed PadDeck hooks and its status line command from \(installer.settingsURL.path).")
        default:
            print("Claude Code hooks: \(installer.status())")
        }
    } catch {
        fail(error.localizedDescription)
    }

case "certificate":
    let store = (try? AgentStore(url: configURL)) ?? { fail("Can't read \(configURL.path)") }()
    let url = configURL.deletingLastPathComponent().appendingPathComponent("web-ca.json")
    do {
        let authority = try LocalCertificateAuthority(url: url, machineName: HostInfo.computerName)
        _ = store
        print(authority.pem, terminator: "")
        FileHandle.standardError.write(Data("\(authority.commonName), SHA-256 \(authority.fingerprint)\n".utf8))
    } catch {
        fail(error.localizedDescription)
    }

case "google":
    let subcommand = arguments.first ?? "status"
    let clientFile = option("--client") ?? (subcommand == "client" ? arguments.dropFirst().first : nil)
    let endpoints: GoogleEndpoints
    if let api = option("--google-api") {
        guard let url = URL(string: api) else { fail("--google-api needs an address") }
        endpoints = .local(url)
    } else {
        endpoints = .google
    }
    let service = GoogleService(folder: configURL.deletingLastPathComponent(), endpoints: endpoints)

    func readClient(_ path: String) throws -> GoogleClient {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let data = try? Data(contentsOf: url) else { fail("Can't read \(url.path)") }
        return try GoogleClient(downloaded: data)
    }

    Task {
        do {
            switch subcommand {
            case "client":
                guard let clientFile else { fail("Which file? paddeck-agent google client FILE") }
                let client = try readClient(clientFile)
                try await service.setClient(client)
                print("Saved the OAuth client \(client.id).")
                print("Now run `paddeck-agent google connect` to sign in.")
            case "connect":
                if let clientFile { try await service.setClient(try readClient(clientFile)) }
                guard service.store.settings.client != nil else {
                    fail("Choose the OAuth client first: paddeck-agent google client FILE (see the README).")
                }
                let email = try await service.signIn { url in
                    print("Sign in to Google in your browser. If it didn't open, open this address on this Mac:\n")
                    print("  \(url.absoluteString)\n")
                    fflush(stdout)
                    let browser = Process()
                    browser.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    browser.arguments = [url.absoluteString]
                    try? browser.run()
                }
                print("Connected to Google as \(email).")
                print("A running PadDeck agent picks this up within a few seconds.")
            case "disconnect":
                let account = service.store.settings.account?.email
                try await service.disconnect()
                print(account.map { "Signed out of Google (\($0))." } ?? "No Google account was connected.")
            case "status":
                let settings = service.store.settings
                print("OAuth client: \(settings.client?.id ?? "not chosen yet (paddeck-agent google client FILE)")")
                if let account = settings.account {
                    print("Account:      \(account.email), connected \(account.connected.formatted())")
                    print("Gmail:        \(account.allows(GoogleScope.gmail) ? "allowed" : "not allowed")")
                    print("Calendar:     \(account.allowsCalendar ? "allowed" : "not allowed")")
                    if let rejected = account.rejected { print("⚠️  \(rejected)") }
                } else {
                    print("Account:      not connected (paddeck-agent google connect)")
                }
            default:
                print(usage)
                exit(2)
            }
            exit(0)
        } catch {
            fail(error.localizedDescription)
        }
    }
    dispatchMain()

case "run":
    let pairOnStart = flag("--pair")
    let pairAppOnStart = flag("--pair-app")
    var options = Agent.Options(storeURL: configURL)
    options.mediaEnabled = !flag("--no-media")
    options.claudeEnabled = !flag("--no-claude")
    options.webEnabled = !flag("--no-web")
    options.googleEnabled = !flag("--no-google")
    options.calendarEnabled = !flag("--no-calendar")
    // For tests: Google's endpoints at a local stand-in.
    if let api = option("--google-api") {
        guard let url = URL(string: api) else { fail("--google-api needs an address") }
        options.googleEndpoints = .local(url)
    }
    if flag("--no-codex") {
        options.codexHome = nil
    } else if let home = option("--codex-home") {
        options.codexHome = URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
    }
    if let root = option("--web-root") {
        options.webRoot = URL(fileURLWithPath: (root as NSString).expandingTildeInPath, isDirectory: true)
    }
    if let hosts = option("--hosts") {
        let list = hosts.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !list.isEmpty, list.allSatisfy(PairingLink.isAllowedHost) else {
            fail("--hosts takes private, link-local, Tailscale, loopback or .local addresses, separated by commas.")
        }
        options.advertisedHosts = list
    }
    if let port = option("--port") {
        guard let value = UInt16(port) else { fail("Invalid port \(port).") }
        options.portOverride = value
    }
    let agent: Agent
    do {
        agent = try Agent(options: options)
    } catch {
        fail("Can't start: \(error.localizedDescription)")
    }

    let googleLine = LastLine()
    agent.onEvent = { event in
        switch event {
        case .listening(let port):
            log("Listening on port \(port) and advertising \(PadDeck.bonjourServiceType) as “\(agent.machine.computerName)”.")
        case .listenerFailed(let message):
            log("⚠️  \(message)")
        case .waitingForFirstPairing:
            log("No iPad is paired yet. Type `p` and Return (or start with --pair) to pair one.")
        case .clientConnected(let device):
            log("🟢 \(device) connected.")
        case .clientDisconnected(let device, let reason):
            log("⚪️ \(device) disconnected\(reason.map { ": \($0)" } ?? ".")")
        case .pairingOffer(let link):
            if let qr = QRCode(link.url.absoluteString) { print("\n" + qr.terminalString() + "\n") }
            log("Scan the QR code with the PadDeck app, or open this link on the iPad (valid for 5 minutes):")
            print("\n  \(link.url.absoluteString)\n")
            fflush(stdout)
        case .webPairingOffer(let pairing):
            if let qr = QRCode(pairing.setupURL.absoluteString) { print("\n" + qr.terminalString() + "\n") }
            log("Scan the QR code with the iPad's Camera app, or open this link in Safari on the iPad:")
            print("\n  \(pairing.setupURL.absoluteString)\n")
            print("  Pairing code: \(pairing.code)  (valid for 5 minutes)")
            print("  Certificate:  \(pairing.fingerprint)  (the setup page shows the same)\n")
            fflush(stdout)
        case .webPanelReady(let panel, let setup):
            log("Web panel at \(panel.absoluteString), setup page for new iPads at \(setup.absoluteString)")
        case .webPanelFailed(let message):
            log("⚠️  \(message)")
        case .pairingEnded(let paired):
            if let paired { log("✅ Paired with \(paired.name).") }
        case .devicesChanged(let devices):
            log("\(devices.count) paired iPad\(devices.count == 1 ? "" : "s").")
        case .googleChanged(let status):
            if let line = googleSummary(status), googleLine.replace(with: line) { log(line) }
        case .log(let text):
            log(text)
        }
    }

    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    interrupt.setEventHandler {
        agent.stop()
        exit(0)
    }
    interrupt.resume()

    agent.start()
    if pairOnStart { agent.startPairing(.web) }
    if pairAppOnStart { agent.startPairing(.app) }

    // Keyboard commands. With stdin closed (e.g. run in the background) this just ends.
    Thread.detachNewThread {
        while let line = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() {
            switch line {
            case "p": agent.startPairing(.web)
            case "a": agent.startPairing(.app)
            case "d":
                let connected = agent.connectedDevices()
                log(connected.isEmpty ? "No iPad connected." : "Connected: \(connected.joined(separator: ", "))")
            case "q":
                agent.stop()
                exit(0)
            case "": break
            default: log("Commands: p = pair an iPad (web panel), a = pair the iPad app, d = connected devices, q = quit")
            }
        }
    }
    dispatchMain()

default:
    print(usage)
    exit(2)
}
