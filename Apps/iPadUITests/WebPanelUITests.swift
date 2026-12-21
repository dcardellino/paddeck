import XCTest

/// Drives the web panel in Mobile Safari against a real PadDeck agent on this Mac. It covers:
/// - the setup page before and after the iPad trusts the agent's certificate
/// - pairing from the QR link
/// - every page in both orientations, and the settings sheet
/// - the weather, with a simulated location
/// - a Claude Code permission prompt answered on the iPad
/// - a Safari relaunch
/// - an update of PadDeck on the Mac, after which the panel reloads itself (but not while its timer runs)
///
/// Run it with `scripts/web-test.sh`. The script starts the agent and passes the setup link and hook details in.
/// It also adds the agent's certificate to the simulator's trust store once this test has photographed the
/// untrusted setup page, as a person would by installing the profile, and updates the agent when this test asks.
final class WebPanelUITests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment
    private let pages = ["Home", "System", "Deck", "AI", "Today"]
    @MainActor private var safari: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.mobilesafari") }

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSetUpPairBrowseAndAnswerInSafari() async throws {
        guard let setup = environment["PADDECK_SETUP_URL"].flatMap(URL.init(string:)),
              let hookURL = environment["PADDECK_HOOK_URL"].flatMap(URL.init(string:)),
              let secret = environment["PADDECK_HOOK_SECRET"] else {
            throw XCTSkip("Run scripts/web-test.sh: it starts an agent and passes the setup link and hook details.")
        }
        let hooks = HookClient(url: hookURL, secret: secret)
        XCUIDevice.shared.orientation = .landscapeLeft

        // As when the iPad's Camera app scans the QR code the Mac shows.
        XCUIDevice.shared.system.open(setup)
        XCTAssertTrue(element("Trust your Mac").waitForExistence(timeout: 30),
                      "The setup page didn't ask to trust the certificate")
        try await Task.sleep(nanoseconds: 500_000_000)
        snapshot("01-setup-untrusted") // web-test.sh now trusts the agent's certificate in the simulator

        // The setup page notices, opens the panel over HTTPS, and the panel pairs with the code from the link. It opens
        // on the page this origin showed last, so go to Home first.
        XCTAssertTrue(element("Settings").waitForExistence(timeout: 40), "The panel didn't open after trusting the certificate")
        element("Home").tap()
        XCTAssertTrue(element("CPU").waitForExistence(timeout: 10), "The Home page didn't show")
        let tip = element("Hide")
        if tip.waitForExistence(timeout: 3) { tip.tap() }

        // Two coding sessions: one at work, one waiting for its user.
        try await hooks.post(["hook_event_name": "SessionStart", "session_id": "web-a", "cwd": "/Users/demo/code/webshop",
                              "source": "startup", "model": "claude-opus-5-5"])
        try await hooks.post(["hook_event_name": "UserPromptSubmit", "session_id": "web-a", "cwd": "/Users/demo/code/webshop",
                              "prompt": "Add Apple Pay to the checkout and update the tests"])
        try await hooks.post(["hook_event_name": "PreToolUse", "session_id": "web-a", "cwd": "/Users/demo/code/webshop",
                              "tool_name": "Edit", "tool_input": ["file_path": "/Users/demo/code/webshop/src/checkout.ts"]])
        try await hooks.post(["hook_event_name": "SessionStart", "session_id": "web-b", "cwd": "/Users/demo/code/api-gateway",
                              "source": "startup", "model": "claude-sonnet-5-5"])
        try await hooks.post(["hook_event_name": "Stop", "session_id": "web-b", "cwd": "/Users/demo/code/api-gateway",
                              "last_assistant_message": "Rate limiting is in place and all 214 tests pass. Want me to open a PR?"])

        // Claude Code's status line input, which PadDeck's status line command forwards: the plan usage. Codex's comes
        // from the session log web-test.sh wrote.
        let now = Int(Date().timeIntervalSince1970)
        let statusLine = HookClient(url: URL(string: hookURL.absoluteString + "/status")!, secret: secret)
        try await statusLine.post(["session_id": "web-a", "cwd": "/Users/demo/code/webshop",
                                   "model": ["id": "claude-opus-5-5", "display_name": "Opus"],
                                   "cost": ["total_cost_usd": 3.12],
                                   "rate_limits": ["five_hour": ["used_percentage": 42, "resets_at": now + 2 * 3600 + 600],
                                                   "seven_day": ["used_percentage": 78, "resets_at": now + 3 * 86400]]])

        // The weather asks for the location (simulated by web-test.sh) and loads from Open-Meteo.
        element("Today").tap()
        let showWeather = element("Show weather")
        if showWeather.waitForExistence(timeout: 5) {
            showWeather.tap()
            await allowAlerts(seconds: 6)
            if !(await wait(timeout: 15) { self.labelContaining("°").exists }) {
                print("The weather didn't load (no network?); carrying on.")
            }
        }

        // Google Calendar's events, from web-test.sh's stand-in for Google, without asking for the Mac's calendars.
        if environment["PADDECK_GOOGLE"] != nil {
            XCTAssertTrue(labelContaining("Standup").waitForExistence(timeout: 15), "Google Calendar's events are missing")
            XCTAssertTrue(labelContaining("Design review").exists)
        }

        // Let a few seconds of stats build up the charts.
        try await Task.sleep(nanoseconds: 4_000_000_000)
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            try await Task.sleep(nanoseconds: 2_500_000_000)
            for (index, page) in pages.enumerated() {
                element(page).tap()
                try await Task.sleep(nanoseconds: 1_200_000_000)
                snapshot("1\(index)-\(page.lowercased())-\(orientation == .portrait ? "portrait" : "landscape")")
            }
        }

        element("Settings").tap()
        XCTAssertTrue(element("Unpair this iPad").waitForExistence(timeout: 5), "Settings didn't open")
        snapshot("20-settings")
        element("Close").tap()

        // Claude Code asks to run a command; the hook waits for the iPad's answer. The request runs off the main
        // actor, which the test needs for driving the UI meanwhile.
        XCUIDevice.shared.orientation = .landscapeLeft
        element("AI").tap()
        XCTAssertTrue(labelContaining("5-hour limit").waitForExistence(timeout: 10), "The AI page shows no plan usage")
        XCTAssertTrue(labelContaining("Weekly limit").exists)
        let request = try hooks.body(["hook_event_name": "PermissionRequest", "session_id": "web-a",
                                      "cwd": "/Users/demo/code/webshop", "tool_name": "Bash",
                                      "tool_input": ["command": "npm test -- --filter checkout",
                                                     "description": "Run the checkout tests"]])
        let answer = Task.detached { try await hooks.send(request) }
        let allow = element("Allow")
        let prompted = await wait(timeout: 15) { allow.exists }
        XCTAssertTrue(prompted, "The permission prompt didn't appear")
        try await Task.sleep(nanoseconds: 800_000_000)
        snapshot("30-permission-prompt")
        allow.tap()

        let output = try await answer.value
        let decision = try XCTUnwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        let specific = try XCTUnwrap(decision["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(specific["hookEventName"] as? String, "PermissionRequest")
        XCTAssertEqual((specific["decision"] as? [String: Any])?["behavior"] as? String, "allow")
        let dismissed = await wait(timeout: 5) { !allow.exists }
        XCTAssertTrue(dismissed, "The prompt stayed after answering")
        snapshot("31-after-answer")

        // The Mac's screens change while the panel is open, as when the menu-bar app's editor saves them: the panel
        // shows the new ones without reloading, still on the page it was showing.
        if let target = environment["PADDECK_LAYOUT_FILE"], let edited = environment["PADDECK_EDITED_LAYOUT"] {
            try Data(contentsOf: URL(fileURLWithPath: edited)).write(to: URL(fileURLWithPath: target), options: .atomic)
            XCTAssertTrue(element("Later").waitForExistence(timeout: 10), "The renamed page didn't show up")
            XCTAssertFalse(element("Today").exists)
            XCTAssertTrue(element("AI").isSelected, "The panel left the page it was showing")
            element("Extra").tap()
            XCTAssertTrue(element("Say Hi").waitForExistence(timeout: 5), "The new page's button is missing")
            if environment["PADDECK_GOOGLE"] != nil {
                // Newest unread conversation first, its sender's name decoded. (Tapping one would open Gmail on the Mac.)
                XCTAssertTrue(labelContaining("Lunch on Friday?").waitForExistence(timeout: 15), "The mail widget shows no mail")
                XCTAssertTrue(labelContaining("Jürgen Müller").exists)
                XCTAssertTrue(labelContaining("Review: new panel layout").exists)
                XCTAssertFalse(labelContaining("Re: Lunch").exists, "An older message of the same conversation showed")
                // This page's calendar shows the two Google calendars chosen for it, one of them not ticked in Google
                // Calendar, and not the other one.
                XCTAssertTrue(labelContaining("Holiday market").waitForExistence(timeout: 15),
                              "The calendar chosen for the widget is missing")
                XCTAssertTrue(labelContaining("Design review").exists)
                XCTAssertFalse(labelContaining("Standup").exists, "A calendar that wasn't chosen showed")
            }
            try await Task.sleep(nanoseconds: 600_000_000)
            snapshot("35-new-screens")
            if environment["PADDECK_GOOGLE"] != nil {
                // The calendar showing all calendars leaves out the one not ticked in Google Calendar.
                element("Later").tap()
                XCTAssertTrue(labelContaining("Standup").waitForExistence(timeout: 5), "The calendar lost its events")
                XCTAssertTrue(labelContaining("Design review").exists)
                // (The page before fades out first.)
                let left = await wait(timeout: 3) { !self.labelContaining("Holiday market").exists }
                XCTAssertTrue(left, "All calendars showed one that isn't ticked in Google Calendar")
                try await Task.sleep(nanoseconds: 600_000_000)
                snapshot("36-all-calendars")
            }
            element("AI").tap()
        }

        // Relaunched, Safari reloads the panel, which reconnects with its saved token on the page it was showing.
        safari.terminate()
        safari.activate()
        XCTAssertTrue(element("CPU").waitForExistence(timeout: 30) || element("AI sessions").waitForExistence(timeout: 5),
                      "The panel didn't come back after relaunching Safari")
        let restored = await wait(timeout: 10) { self.element("AI").isSelected }
        XCTAssertTrue(restored, "The last page wasn't restored")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        snapshot("40-relaunched")

        // PadDeck is updated on the Mac: web-test.sh restarts the agent, which then serves the next version of the
        // panel's files (it says so on screen). The panel reloads itself to match, but not while its timer runs.
        if let update = environment["PADDECK_UPDATE_FILE"] {
            let nextVersion = "The next version of the panel"
            let timerPage = environment["PADDECK_EDITED_LAYOUT"] != nil ? "Later" : "Today"
            element(timerPage).tap()
            XCTAssertTrue(element("Start").waitForExistence(timeout: 5), "The timer is missing")
            element("Start").tap()
            XCTAssertTrue(element("Pause").waitForExistence(timeout: 5), "The timer didn't start")
            FileManager.default.createFile(atPath: update, contents: Data())
            XCTAssertTrue(labelContaining("Not reachable").waitForExistence(timeout: 20),
                          "The panel didn't notice the agent stopping")
            let back = await wait(timeout: 30) {
                !self.labelContaining("Not reachable").exists && !self.element("Connecting…").exists
            }
            XCTAssertTrue(back, "The panel didn't reconnect to the updated agent")
            // Longer than the panel waits between looks.
            try await Task.sleep(nanoseconds: 4_500_000_000)
            XCTAssertFalse(labelContaining(nextVersion).exists, "The panel reloaded while its timer ran")
            XCTAssertTrue(element("Pause").exists, "The timer stopped")
            element("Reset").tap()
            XCTAssertTrue(labelContaining(nextVersion).waitForExistence(timeout: 20),
                          "The panel didn't reload into the updated files")
            let same = await wait(timeout: 10) { self.element(timerPage).isSelected }
            XCTAssertTrue(same, "The panel left the page it was showing")
            try await Task.sleep(nanoseconds: 1_000_000_000)
            snapshot("50-updated")
        }
    }

    // MARK: Helpers

    /// The first element in the page with this exact label.
    @MainActor
    private func element(_ label: String) -> XCUIElement {
        safari.webViews.firstMatch.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func labelContaining(_ text: String) -> XCUIElement {
        safari.webViews.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Accepts the location prompts (Safari's for the site, and the system's for Safari), whatever the language:
    /// the last button allows.
    @MainActor
    private func allowAlerts(seconds: TimeInterval) async {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            for alert in [safari.alerts.firstMatch, springboard.alerts.firstMatch] where alert.exists {
                let buttons = alert.buttons
                if buttons.count > 0 { buttons.element(boundBy: buttons.count - 1).tap() }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    /// Polls without blocking the main actor.
    @MainActor
    private func wait(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return condition()
    }

    /// Keeps the screenshot in the test results, and writes it to PADDECK_SCREENSHOTS if set.
    @MainActor
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = environment["PADDECK_SCREENSHOTS"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }
}
