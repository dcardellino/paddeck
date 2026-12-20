#if os(macOS)
import AppKit
import PadDeckKit
import SwiftUI
import UniformTypeIdentifiers

/// What the Google window shows: the agent's Google connection.
public struct GoogleSetupStatus: Equatable, Sendable {
    /// The OAuth client's ID, once one is chosen.
    public var client: String?
    /// The connected account's address.
    public var account: String?
    public var mail: GoogleState
    public var calendar: GoogleState
    public var problem: String?
    /// A sign-in is waiting for the browser.
    public var signingIn: Bool

    public init(client: String?, account: String?, mail: GoogleState, calendar: GoogleState, problem: String?,
                signingIn: Bool) {
        self.client = client
        self.account = account
        self.mail = mail
        self.calendar = calendar
        self.problem = problem
        self.signingIn = signingIn
    }

    /// Google no longer accepts the sign-in.
    public var needsSignIn: Bool { mail == .signInAgain || calendar == .signInAgain }
}

/// What the Google window's buttons do.
public struct GoogleSetupActions {
    public var chooseClientFile: (URL) -> Void
    public var enterClient: (_ id: String, _ secret: String) -> Void
    public var signIn: () -> Void
    public var cancelSignIn: () -> Void
    public var disconnect: () -> Void
    public var customizeScreens: () -> Void

    public init(chooseClientFile: @escaping (URL) -> Void, enterClient: @escaping (String, String) -> Void,
                signIn: @escaping () -> Void, cancelSignIn: @escaping () -> Void, disconnect: @escaping () -> Void,
                customizeScreens: @escaping () -> Void) {
        self.chooseClientFile = chooseClientFile
        self.enterClient = enterClient
        self.signIn = signIn
        self.cancelSignIn = cancelSignIn
        self.disconnect = disconnect
        self.customizeScreens = customizeScreens
    }
}

/// The menu-bar app's "Connect Google" window: the OAuth client from Google Cloud, then the sign-in in the browser;
/// once connected, how Gmail and Google Calendar are doing.
public struct GoogleSetupView: View {
    private let status: GoogleSetupStatus?
    private let message: String?
    private let actions: GoogleSetupActions
    @State private var showsManualEntry = false
    @State private var manualID = ""
    @State private var manualSecret = ""
    @State private var confirmsDisconnect = false

    /// The Mail widget's color on the iPad.
    static let mailColor = Color(red: 0x81 / 255, green: 0x8C / 255, blue: 0xF8 / 255)

    /// `status` is nil when Google is turned off.
    public init(status: GoogleSetupStatus?, message: String?, actions: GoogleSetupActions) {
        self.status = status
        self.message = message
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if let status {
                if let account = status.account, !status.needsSignIn {
                    connected(status, account: account)
                } else {
                    steps(status)
                }
            } else {
                Text("Google isn't available in this copy of PadDeck.")
                    .foregroundColor(.secondary)
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: 540)
        .confirmationDialog("Disconnect \(status?.account ?? "Google")?", isPresented: $confirmsDisconnect) {
            Button("Disconnect", role: .destructive) { actions.disconnect() }
        } message: {
            Text("PadDeck signs out at Google and the iPad stops showing Gmail and Google Calendar. The OAuth client "
                 + "stays, so connecting again takes one sign-in.")
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Self.mailColor.opacity(0.18))
                Image(systemName: "envelope.fill").font(.system(size: 20)).foregroundColor(Self.mailColor)
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Gmail and Google Calendar").font(.title2.weight(.semibold))
                Text("Unread mail and your calendars’ events on the iPad. PadDeck reads only senders, subjects and "
                     + "times, never what an email says, and changes nothing. It signs in with an app you create in "
                     + "Google Cloud, so your mail goes only between Google and this Mac.")
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Setting up

    @ViewBuilder
    private func steps(_ status: GoogleSetupStatus) -> some View {
        let hasClient = status.client != nil
        let again = status.needsSignIn
        if again {
            Label(status.problem ?? "Google no longer accepts PadDeck's sign-in.",
                  systemImage: "exclamationmark.circle.fill")
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            step(1, "Create PadDeck’s app in Google Cloud", done: hasClient) {
                // One literal, so SwiftUI reads the markdown.
                Text("""
                    Google Cloud’s Personal mode makes an app that only you can sign in to. Choose **Desktop app** as \
                    the type, accept the terms, click **Continue**, then **Download JSON**.
                    """)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Button("Open Google Cloud") { NSWorkspace.shared.open(GoogleLinks.personalSetup) }
                    Button("No Personal mode?") { NSWorkspace.shared.open(GoogleLinks.clients) }
                        .buttonStyle(.link)
                        .help("Create an OAuth client of type Desktop app under Google Auth Platform › Clients. "
                              + "PadDeck's README explains the steps.")
                }
            }
            step(2, "Turn on Gmail and Google Calendar", done: false) {
                Text("Google may have done this already. If not, open each and click **Enable**.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Gmail API") { NSWorkspace.shared.open(GoogleLinks.gmailAPI) }
                    Button("Google Calendar API") { NSWorkspace.shared.open(GoogleLinks.calendarAPI) }
                }
            }
            step(3, "Choose the file you downloaded", done: hasClient) {
                if let client = status.client {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text(Self.shortClient(client)).font(.callout.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button("Change…") { chooseFile() }
                    }
                } else {
                    HStack {
                        Button("Choose File…") { chooseFile() }
                        Text("client_secret_….json, usually in Downloads").font(.caption).foregroundColor(.secondary)
                    }
                }
                DisclosureGroup("Enter the client ID instead", isExpanded: $showsManualEntry) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Client ID (…apps.googleusercontent.com)", text: $manualID)
                        SecureField("Client secret", text: $manualSecret)
                        Button("Save") {
                            actions.enterClient(manualID, manualSecret)
                            manualSecret = ""
                        }
                        .disabled(manualID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 6)
                }
                .font(.callout)
            }
        }
        step(again ? 1 : 4, again ? "Sign in again" : "Sign in", done: false) {
            if status.signingIn {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser.")
                    Spacer()
                    Button("Cancel") { actions.cancelSignIn() }
                }
            } else {
                Text("Google asks whether PadDeck may see your email’s metadata and your calendars. Leave every box "
                     + "ticked.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Sign In with Google") { actions.signIn() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasClient)
            }
        }
    }

    private func step<Content: View>(_ number: Int, _ title: String, done: Bool,
                                     @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.secondary.opacity(0.25))
                if done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                } else {
                    Text("\(number)").font(.system(size: 12, weight: .semibold))
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
            Spacer(minLength: 0)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Choose the OAuth client file you downloaded from Google Cloud."
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            actions.chooseClientFile(url)
        }
    }

    /// `1234…ab.apps.googleusercontent.com`
    static func shortClient(_ id: String) -> String {
        let suffix = ".apps.googleusercontent.com"
        guard id.hasSuffix(suffix) else { return id }
        let name = id.dropLast(suffix.count)
        return name.count > 14 ? "\(name.prefix(6))…\(name.suffix(6))\(suffix)" : id
    }

    // MARK: Connected

    private func connected(_ status: GoogleSetupStatus, account: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green).font(.title3)
                Text("Connected as \(account)").font(.headline).textSelection(.enabled)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Gmail").foregroundColor(.secondary)
                    stateLabel(status.mail)
                }
                GridRow {
                    Text("Google Calendar").foregroundColor(.secondary)
                    stateLabel(status.calendar)
                }
            }
            if let problem = status.problem {
                Text(problem)
                    .font(.callout)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The Calendar widget shows Google’s events with the Mac’s. For mail, add the Mail widget to a "
                 + "screen. PadDeck reads Gmail every minute and the calendars every five minutes while an iPad "
                 + "shows them.")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Customize Screens…") { actions.customizeScreens() }
                Spacer()
                Button("Disconnect…") { confirmsDisconnect = true }
            }
        }
    }

    private func stateLabel(_ state: GoogleState) -> some View {
        let (text, symbol, color): (String, String, Color) = switch state {
        case .ok: ("Connected", "checkmark.circle.fill", .green)
        case .notConnected: ("Not connected", "circle", .secondary)
        case .signInAgain: ("Sign in again", "exclamationmark.circle.fill", .orange)
        case .notAllowed: ("Not allowed", "nosign", .orange)
        case .unavailable: ("Not working", "exclamationmark.triangle.fill", .orange)
        }
        return Label(text, systemImage: symbol).foregroundColor(color)
    }
}
#endif
