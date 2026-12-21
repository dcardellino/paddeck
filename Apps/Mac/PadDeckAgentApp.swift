import AppKit
import PadDeckAgentCore
import PadDeckEditor
import PadDeckKit
import SwiftUI

@main
struct PadDeckAgentApp: App {
    @StateObject private var controller = AgentController()

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(controller)
        } label: {
            Image(systemName: controller.connected.isEmpty ? "square.grid.3x3" : "square.grid.3x3.fill")
                .accessibilityLabel("PadDeck")
        }
        .menuBarExtraStyle(.window)

        Window("Pair an iPad", id: "pair") {
            PairingWindow()
                .environmentObject(controller)
        }
        .windowResizability(.contentSize)

        Window("Customize Screens", id: "screens") {
            ScreenEditorWindow()
                .environmentObject(controller)
        }
        .defaultSize(width: 1240, height: 800)

        Window("Connect Google", id: "google") {
            GoogleWindow()
                .environmentObject(controller)
        }
        .windowResizability(.contentSize)
    }
}

/// The screen editor, or why it can't open.
struct ScreenEditorWindow: View {
    @EnvironmentObject private var controller: AgentController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let storage = controller.screenStorage {
            ScreenEditor(storage: storage, allowsShellCommands: controller.allowShellActions,
                         calendars: controller.calendarProvider {
                             openWindow(id: "google")
                             NSApp.activate(ignoringOtherApps: true)
                         })
                .frame(minWidth: 980, minHeight: 620)
        } else {
            Text(controller.problem ?? "PadDeck couldn't start, so its screens can't be changed.")
                .foregroundColor(.secondary)
                .padding(40)
        }
    }
}

/// The menu-bar panel: status, iPads, Claude Code hooks, permissions and settings.
struct MenuContent: View {
    @EnvironmentObject private var controller: AgentController
    @Environment(\.openWindow) private var openWindow
    @State private var revoking: PairedDevice?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            devicesSection
            Divider()
            section("Screens") {
                HStack {
                    Text("Pages, widgets and buttons on the iPad.")
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Customize…") { show("screens") }
                }
            }
            if let google = controller.googleStatus {
                Divider()
                googleSection(google)
            }
            Divider()
            section("Claude Code") {
                HStack {
                    Text(hookText).foregroundColor(.secondary)
                    Spacer()
                    Button(controller.hookStatus == .installed ? "Remove Hooks" : "Install Hooks") {
                        controller.setHooksInstalled(controller.hookStatus != .installed)
                    }
                }
                Text("Shows sessions on the iPad and lets it answer permission prompts. Changes ~/.claude/settings.json, with a backup.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            section("Permissions") {
                HStack {
                    Label(controller.accessibilityGranted ? "Accessibility allowed" : "Accessibility needed",
                          systemImage: controller.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(controller.accessibilityGranted ? .green : .orange)
                    Spacer()
                    if !controller.accessibilityGranted {
                        Button("Allow…") { controller.requestAccessibility() }
                    }
                }
                Text("Needed for key-combination and media-key buttons.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Divider()
            section("Settings") {
                Toggle("Allow shell-command buttons", isOn: $controller.allowShellActions)
                Toggle("Launch at login", isOn: Binding(get: { controller.launchesAtLogin },
                                                         set: { controller.setLaunchAtLogin($0) }))
            }
            if let message = controller.message {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button("Quit PadDeck") { controller.quit() }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(WindowReader { MenuBarPanel.shared.window = $0 })
        .task {
            // Permissions can change in System Settings while the panel is open.
            while !Task.isCancelled {
                controller.refreshStatus()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .confirmationDialog("Revoke \(revoking?.name ?? "this iPad")?", isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            Button("Revoke", role: .destructive) {
                if let revoking { controller.revoke(revoking) }
            }
        } message: {
            Text("It disconnects and has to pair again.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 22))
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("PadDeck").font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundColor(controller.problem == nil ? .secondary : .red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusText: String {
        if let problem = controller.problem ?? controller.webProblem { return problem }
        if let web = controller.webPanel {
            return "Web panel at \(web.panel.host ?? controller.machineName):\(web.panel.port.map(String.init) ?? "")"
        }
        if let port = controller.listeningPort {
            return "\(controller.machineName) is ready on port \(port)."
        }
        return "Pair an iPad to start."
    }

    private func googleSection(_ status: GoogleStatus) -> some View {
        let again = status.setup.needsSignIn
        let (text, button): (String, String) = if status.client == nil {
            ("Gmail and Google Calendar on the iPad.", "Set Up…")
        } else if let account = status.account {
            again ? ("Sign in to Google again.", "Sign In…") : ("Connected as \(account)", "Manage…")
        } else {
            ("Not connected.", "Connect…")
        }
        return section("Google") {
            HStack {
                Text(text)
                    .foregroundColor(again ? .orange : .secondary)
                    .lineLimit(status.account != nil && !again ? 1 : nil)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(button) { show("google") }
            }
            if status.account != nil, !again, let problem = status.problem {
                Text(problem)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var hookText: String {
        switch controller.hookStatus {
        case .installed: "Hooks installed"
        case .outdated: "Hooks need updating"
        case .notInstalled: "Hooks not installed"
        }
    }

    private var devicesSection: some View {
        section("iPads") {
            if controller.devices.isEmpty {
                Text("No iPad paired yet.").foregroundColor(.secondary)
            }
            ForEach(controller.devices) { device in
                let online = controller.connected.contains(device.name)
                HStack(spacing: 8) {
                    Circle().fill(online ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                        Text((device.isWeb ? "Web panel · " : "App · ")
                             + (online ? "Connected" : device.lastSeen.map { "Last seen \($0.formatted(.relative(presentation: .named)))" } ?? "Not connected yet"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Revoke") { revoking = device }
                        .controlSize(.small)
                }
            }
            Button {
                controller.startPairing()
                show("pair")
            } label: {
                Label("Pair an iPad…", systemImage: "qrcode")
            }
        }
    }

    /// Opens one of the app's windows in front, and closes the panel so it doesn't stay on top of it.
    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
        MenuBarPanel.shared.close()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            content()
        }
    }
}

/// The menu-bar panel. SwiftUI keeps a window-style menu-bar extra open in front of a window opened from it, and has
/// no way to close it. Closing its window directly isn't enough: the menu bar still thinks it's open, and the next click
/// on the icon does nothing. So this ends it the way a click on the icon does. Both ways use AppKit internals, looked up
/// at run time; where they're missing the panel just stays open.
@MainActor
final class MenuBarPanel {
    static let shared = MenuBarPanel()
    weak var window: NSWindow?

    func close() {
        guard let window, window.isVisible, let item = Self.statusItem() else { return }
        // macOS 27 and later: the open panel is an "expanded interface session" of the status item.
        if let session = item.object(for: "expandedInterfaceSession"), session.responds(to: NSSelectorFromString("cancel")) {
            _ = session.perform(NSSelectorFromString("cancel"))
            return
        }
        // Earlier: SwiftUI handles a click on the icon's button.
        item.button?.performClick(nil)
    }

    /// The app's status item. AppKit doesn't list them, but each sits in a status-bar window that knows its item.
    private static func statusItem() -> NSStatusItem? {
        NSApp.windows.lazy
            .filter { $0.className.contains("StatusBarWindow") }
            .compactMap { $0.object(for: "statusItem") as? NSStatusItem }
            .first { $0.button?.window != nil }
    }
}

private extension NSObject {
    /// An object property AppKit doesn't publish, or nil if this object has no such property.
    func object(for name: String) -> NSObject? {
        let getter = NSSelectorFromString(name)
        guard responds(to: getter) else { return nil }
        return perform(getter)?.takeUnretainedValue() as? NSObject
    }
}

/// Reports the window a SwiftUI view ends up in.
struct WindowReader: NSViewRepresentable {
    let found: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Reader(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Reader: NSView {
        let found: @MainActor (NSWindow?) -> Void

        init(found: @escaping @MainActor (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found(window)
        }
    }
}

/// Shows the pairing QR code, code and link until an iPad pairs or the code expires.
struct PairingWindow: View {
    @EnvironmentObject private var controller: AgentController
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(spacing: 16) {
            if let paired = controller.justPaired {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.green)
                Text("Paired with \(paired.name)").font(.title2.weight(.semibold))
                if paired.isWeb {
                    Text("Tip: in Safari on the iPad, tap Share › Add to Home Screen to open PadDeck full screen.")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            } else if let pairing = controller.webPairing {
                Text("Scan with the iPad").font(.title2.weight(.semibold))
                Text("Point the iPad's Camera app at this code and open the link in Safari. The first time, Safari asks you to trust this Mac's certificate.")
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                qrCode(pairing.setupURL.absoluteString)
                VStack(spacing: 4) {
                    Text("Or open PadDeck in Safari and enter")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(pairing.code)
                        .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Text("Certificate \(pairing.fingerprint)")
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                        .help("The setup page on the iPad shows the same fingerprint.")
                }
                buttons(link: pairing.setupURL.absoluteString)
                countdown(pairing.expires)
                Button("Pair the PadDeck app instead") { controller.startPairing(.app) }
                    .buttonStyle(.link)
                    .font(.caption)
            } else if let link = controller.pairingLink {
                Text("Scan with the PadDeck app").font(.title2.weight(.semibold))
                Text("Open the PadDeck app on the iPad and point its camera at this code, or scan it with the Camera app.")
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                qrCode(link.url.absoluteString)
                buttons(link: link.url.absoluteString)
                if let expires = link.expires { countdown(expires) }
                Button("Use the web panel instead") { controller.startPairing(.web) }
                    .buttonStyle(.link)
                    .font(.caption)
            } else if controller.pairingRequested {
                ProgressView()
                Text("Preparing a pairing code…").foregroundColor(.secondary)
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 48))
                    .foregroundColor(.secondary)
                Text("No pairing code is open.").foregroundColor(.secondary)
                Button("Show a Pairing Code") { controller.startPairing() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 400)
        .onDisappear {
            if controller.pairingRequested || controller.pairingLink != nil || controller.webPairing != nil {
                controller.cancelPairing()
            }
        }
    }

    @ViewBuilder
    private func qrCode(_ text: String) -> some View {
        if let image = QRCode(text)?.cgImage(scale: 10, quietZone: 4) {
            Image(decorative: image, scale: 2)
                .interpolation(.none)
                .resizable()
                .frame(width: 260, height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func buttons(link: String) -> some View {
        HStack {
            Button(copied ? "Copied" : "Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
                copied = true
            }
            Button("Cancel") {
                controller.cancelPairing()
                dismiss()
            }
        }
    }

    private func countdown(_ expires: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(expires.timeIntervalSince(context.date)))
            Text("The code works once and expires in \(left / 60):\(String(format: "%02d", left % 60)).")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
