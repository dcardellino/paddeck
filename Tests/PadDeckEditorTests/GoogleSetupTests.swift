#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PadDeckEditor
@testable import PadDeckKit

@MainActor
@Suite struct GoogleSetupTests {
    @Test func shortensLongClientIDs() {
        #expect(GoogleSetupView.shortClient("123456789012-abcdefghijklmnop.apps.googleusercontent.com")
                == "123456…klmnop.apps.googleusercontent.com")
        #expect(GoogleSetupView.shortClient("1-x.apps.googleusercontent.com") == "1-x.apps.googleusercontent.com")
        #expect(GoogleSetupView.shortClient("not-a-client") == "not-a-client")
    }

    @Test func signInAgainWhenEitherServiceSaysSo() {
        var status = GoogleSetupStatus(client: "c", account: "a", mail: .ok, calendar: .ok, problem: nil,
                                       signingIn: false)
        #expect(!status.needsSignIn)
        status.calendar = .signInAgain
        #expect(status.needsSignIn)
        status = GoogleSetupStatus(client: "c", account: "a", mail: .signInAgain, calendar: .notAllowed, problem: nil,
                                   signingIn: false)
        #expect(status.needsSignIn)
    }

    /// Renders the Google window offscreen, for looking at: set PADDECK_EDITOR_SNAPSHOTS to a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PADDECK_EDITOR_SNAPSHOTS"] != nil))
    func rendersTheGoogleWindow() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PADDECK_EDITOR_SNAPSHOTS"] ?? "/tmp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let client = "123456789012-abcdefghijklmnop.apps.googleusercontent.com"
        func status(client: String? = nil, account: String? = nil, mail: GoogleState = .notConnected,
                    calendar: GoogleState = .notConnected, problem: String? = nil, signingIn: Bool = false)
            -> GoogleSetupStatus {
            GoogleSetupStatus(client: client, account: account, mail: mail, calendar: calendar, problem: problem,
                              signingIn: signingIn)
        }
        try render("g1-not-set-up", status(), appearance: .darkAqua, to: folder)
        try render("g2-client-chosen", status(client: client), appearance: .aqua, to: folder)
        try render("g3-signing-in", status(client: client, signingIn: true), appearance: .darkAqua, to: folder)
        try render("g4-connected", status(client: client, account: "jane@example.com", mail: .ok, calendar: .ok),
                   appearance: .darkAqua, to: folder)
        try render("g5-api-off", status(client: client, account: "jane@example.com", mail: .unavailable, calendar: .ok,
                                        problem: "The Gmail API is turned off in your Google Cloud project. Turn it "
                                            + "on at \(GoogleLinks.gmailAPI.absoluteString), then wait a minute."),
                   appearance: .aqua, to: folder)
        try render("g6-sign-in-again", status(client: client, account: "jane@example.com", mail: .signInAgain,
                                              calendar: .signInAgain,
                                              problem: "Google no longer accepts PadDeck's sign-in (Token has been "
                                                  + "expired or revoked.). Sign in again."),
                   message: "The sign-in was cancelled.", appearance: .darkAqua, to: folder)
    }

    private func render(_ name: String, _ status: GoogleSetupStatus?, message: String? = nil,
                        appearance: NSAppearance.Name, to folder: URL) throws {
        let actions = GoogleSetupActions(chooseClientFile: { _ in }, enterClient: { _, _ in }, signIn: {},
                                         cancelSignIn: {}, disconnect: {}, customizeScreens: {})
        let hosting = NSHostingView(rootView: GoogleSetupView(status: status, message: message, actions: actions)
            .background(Color(nsColor: .windowBackgroundColor)))
        let size = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled, .closable], backing: .buffered,
                              defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }
}
#endif
