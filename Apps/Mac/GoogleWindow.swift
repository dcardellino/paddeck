import AppKit
import PadDeckAgentCore
import PadDeckEditor
import PadDeckKit
import SwiftUI

/// Connects Gmail and Google Calendar. The window itself is `GoogleSetupView`, in PadDeckEditor.
struct GoogleWindow: View {
    @EnvironmentObject private var controller: AgentController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GoogleSetupView(status: controller.googleStatus?.setup, message: controller.googleMessage, actions: GoogleSetupActions(
            chooseClientFile: { controller.chooseGoogleClient(file: $0) },
            enterClient: { controller.setGoogleClient(id: $0, secret: $1) },
            signIn: { controller.connectGoogle() },
            cancelSignIn: { controller.cancelGoogleSignIn() },
            disconnect: { controller.disconnectGoogle() },
            customizeScreens: {
                openWindow(id: "screens")
                NSApp.activate(ignoringOtherApps: true)
            }))
    }
}

extension GoogleStatus {
    /// What the Google window shows.
    var setup: GoogleSetupStatus {
        GoogleSetupStatus(client: client, account: account, mail: mail, calendar: calendar, problem: problem,
                          signingIn: signingIn)
    }
}
