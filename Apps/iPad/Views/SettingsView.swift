import PadDeckKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sessions: LiveSessions
    @Environment(\.dismiss) private var dismiss
    @State private var confirmForget = false
    @State private var confirmReset = false

    var body: some View {
        NavigationView {
            Form {
                macSection
                Section {
                    Toggle("Answer permission prompts here", isOn: $model.approvalsEnabled)
                    HStack {
                        Text("Hooks on the Mac")
                        Spacer()
                        Text(!model.isConnected ? "–" : sessions.snapshot.hooksInstalled ? "Installed" : "Not installed")
                            .foregroundColor(.secondary)
                    }
                } header: {
                    Text("Claude Code")
                } footer: {
                    Text("When on, Claude Code's permission prompts appear on this iPad first. If you don't answer within the time set on the Mac (60 seconds by default), or tap Ask on Mac, the terminal asks as usual. Install the hooks with `paddeck-agent hooks install`.")
                }
                Section {
                    Toggle("Keep the screen on", isOn: $model.keepAwake)
                    Button("Reset pages to the default layout") { confirmReset = true }
                } header: {
                    Text("Panel")
                } footer: {
                    Text("With the screen kept on, the iPad doesn't lock while PadDeck is open. Keep it plugged in.")
                }
                Section {
                    TextField("Name", text: $model.deviceName)
                } header: {
                    Text("This iPad")
                } footer: {
                    Text("The name your Mac shows for this iPad.")
                }
                Section {
                    row("App", DeviceInfo.appVersion)
                    row("Protocol", "\(PadDeck.protocolVersion)")
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .confirmationDialog("Reset all pages?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Layout", role: .destructive) { model.resetLayout() }
        } message: {
            Text("Your pages go back to the default widgets and buttons.")
        }
    }

    @ViewBuilder
    private var macSection: some View {
        Section {
            if let mac = model.mac {
                row("Name", model.welcome?.agentName ?? mac.name)
                row("Status", statusText)
                if let machine = model.welcome?.machine {
                    row("Chip", machine.chip)
                    row("macOS", machine.osVersion)
                }
                if let welcome = model.welcome {
                    row("Agent", welcome.agentVersion)
                    if !welcome.capabilities.accessibility {
                        Label("Key presses and media keys need the Accessibility permission on the Mac.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundColor(.orange)
                    }
                }
                row("Addresses", mac.hosts.joined(separator: ", "))
                Button("Forget This Mac", role: .destructive) { confirmForget = true }
                    .confirmationDialog("Forget \(mac.name)?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Forget", role: .destructive) {
                            model.forgetMac()
                            dismiss()
                        }
                    } message: {
                        Text("You'll need to pair again. To revoke this iPad's key on the Mac too, remove it there.")
                    }
            }
        } header: {
            Text("Mac")
        }
    }

    private var statusText: String {
        switch model.status {
        case .connected: "Connected"
        case .idle, .searching: "Looking for the Mac"
        case .connecting(let host): "Connecting to \(host)"
        case .offline(let reason): reason
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundColor(.secondary).multilineTextAlignment(.trailing)
        }
    }
}
