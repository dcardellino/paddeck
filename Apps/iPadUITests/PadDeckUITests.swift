import XCTest

/// Drives the iPad app against a real PadDeck agent on this Mac: pairs, browses every page in both orientations,
/// and answers a Claude Code permission prompt, playing Claude Code's part by posting hook events to the agent.
///
/// Run it with `scripts/ui-test.sh`, which starts the agent and passes the pairing link and hook details in.
final class PadDeckUITests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment
    private let pages = ["Home", "System", "Deck", "AI", "Today"]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testPairBrowseAndAnswerAPermissionPrompt() async throws {
        guard let link = environment["PADDECK_PAIR_LINK"], let hookURL = environment["PADDECK_HOOK_URL"],
              let secret = environment["PADDECK_HOOK_SECRET"] else {
            throw XCTSkip("Run scripts/ui-test.sh: it starts an agent and passes the pairing link and hook details.")
        }
        let hooks = HookClient(url: URL(string: hookURL)!, secret: secret)
        let agentName = URLComponents(string: link)?.queryItems?.first { $0.name == "n" }?.value ?? ""

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-PadDeckReset", "YES", "-page", "Home"]
        app.launch()

        // The scanner asks for the camera. Decline (the first button, whatever the language), so the test never
        // turns on the Mac's webcam; pairing goes through the link instead.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.firstMatch.waitForExistence(timeout: 4) {
            springboard.alerts.firstMatch.buttons.element(boundBy: 0).tap()
        }
        snapshot("01-pairing", app)

        // Pair through the link, as when the iPad's Camera app scans the Mac's QR code. (Typing into the link field
        // works by hand, but XCUITest can't see keyboard focus while the simulator has a hardware keyboard.)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 10))
        XCUIDevice.shared.system.open(URL(string: link)!)
        if springboard.alerts.firstMatch.waitForExistence(timeout: 3) {
            // "Open in PadDeck?": the last button opens.
            let buttons = springboard.alerts.firstMatch.buttons
            buttons.element(boundBy: buttons.count - 1).tap()
        }
        let confirm = app.buttons["confirmPair"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        snapshot("02-confirm", app)
        confirm.tap()

        let badge = app.descendants(matching: .any)["connection"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15))
        let connected = await wait(timeout: 20) { badge.label == agentName }
        XCTAssertTrue(connected, "Not connected; badge says “\(badge.label)”")

        // Two coding sessions: one at work, one waiting for its user.
        try await hooks.post(["hook_event_name": "SessionStart", "session_id": "ui-a", "cwd": "/Users/demo/code/webshop",
                              "source": "startup", "model": "claude-opus-5-5"])
        try await hooks.post(["hook_event_name": "UserPromptSubmit", "session_id": "ui-a", "cwd": "/Users/demo/code/webshop",
                              "prompt": "Add Apple Pay to the checkout and update the tests"])
        try await hooks.post(["hook_event_name": "PreToolUse", "session_id": "ui-a", "cwd": "/Users/demo/code/webshop",
                              "tool_name": "Edit", "tool_input": ["file_path": "/Users/demo/code/webshop/src/checkout.ts"]])
        try await hooks.post(["hook_event_name": "SessionStart", "session_id": "ui-b", "cwd": "/Users/demo/code/api-gateway",
                              "source": "startup", "model": "claude-sonnet-5-5"])
        try await hooks.post(["hook_event_name": "Stop", "session_id": "ui-b", "cwd": "/Users/demo/code/api-gateway",
                              "last_assistant_message": "Rate limiting is in place and all 214 tests pass. Want me to open a PR?"])

        // Let a few seconds of stats build up the charts.
        try await Task.sleep(nanoseconds: 4_000_000_000)
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            try await Task.sleep(nanoseconds: 1_000_000_000)
            for (index, page) in pages.enumerated() {
                app.buttons["page-\(page)"].tap()
                try await Task.sleep(nanoseconds: 1_200_000_000)
                snapshot("1\(index)-\(page.lowercased())-\(orientation == .portrait ? "portrait" : "landscape")", app)
            }
        }

        // Claude Code asks to run a command; the hook waits for the iPad's answer. The request runs off the main
        // actor, which the test needs for driving the UI meanwhile.
        app.buttons["page-AI"].tap()
        let request = try hooks.body(["hook_event_name": "PermissionRequest", "session_id": "ui-a",
                                      "cwd": "/Users/demo/code/webshop", "tool_name": "Bash",
                                      "tool_input": ["command": "npm test -- --filter checkout",
                                                     "description": "Run the checkout tests"]])
        let answer = Task.detached { try await hooks.send(request) }
        let allow = app.buttons["permission-allow"]
        let prompted = await wait(timeout: 15) { allow.exists }
        XCTAssertTrue(prompted, "The permission prompt didn't appear")
        try await Task.sleep(nanoseconds: 600_000_000)
        snapshot("30-permission-prompt", app)
        allow.tap()

        let output = try await answer.value
        let decision = try XCTUnwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        let specific = try XCTUnwrap(decision["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(specific["hookEventName"] as? String, "PermissionRequest")
        XCTAssertEqual((specific["decision"] as? [String: Any])?["behavior"] as? String, "allow")
        let dismissed = await wait(timeout: 5) { !allow.exists }
        XCTAssertTrue(dismissed, "The prompt stayed after answering")
        snapshot("31-after-answer", app)

        // Relaunched, the app finds the Mac again with the saved key and address, on the page it was showing.
        app.terminate()
        app.launchArguments = []
        app.launch()
        let badgeAgain = app.descendants(matching: .any)["connection"]
        let reconnected = await wait(timeout: 20) { badgeAgain.exists && badgeAgain.label == agentName }
        XCTAssertTrue(reconnected, "Didn't reconnect after relaunch; badge says “\(badgeAgain.label)”")
        XCTAssertTrue(app.buttons["page-AI"].isSelected, "The last page wasn't restored")
        snapshot("40-relaunched", app)
    }

    // MARK: Helpers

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
    private func snapshot(_ name: String, _ app: XCUIApplication) {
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

/// Posts Claude Code hook events to the agent, as Claude Code's hook command would.
struct HookClient: Sendable {
    let url: URL
    let secret: String

    @discardableResult
    func post(_ event: [String: Any]) async throws -> Data {
        try await send(body(event))
    }

    func body(_ event: [String: Any]) throws -> Data {
        var body = event
        body["transcript_path"] = "/tmp/paddeck-ui-test.jsonl"
        return try JSONSerialization.data(withJSONObject: body)
    }

    func send(_ body: Data) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(secret, forHTTPHeaderField: "X-PadDeck-Secret")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw NSError(domain: "HookClient", code: status,
                          userInfo: [NSLocalizedDescriptionKey: "Hook request failed with HTTP \(status)"])
        }
        return data
    }
}
