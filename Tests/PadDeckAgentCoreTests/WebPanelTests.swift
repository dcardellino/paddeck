import Foundation
import Security
import Testing
@testable import PadDeckAgentCore
@testable import PadDeckKit

/// The web panel's files in the source tree, so tests check what the agent serves.
let staticFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/PadDeckAgentCore/Web/Static", isDirectory: true)

@Suite("WebSocket frames")
struct WebSocketFrameTests {
    @Test func acceptValueMatchesTheRFC() {
        #expect(WebSocketFrame.acceptValue(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func maskedFramesOfEverySizeRoundTrip() throws {
        for size in [0, 5, 125, 126, 4000, 65_535, 65_536, 70_000] {
            let payload = Data((0..<size).map { UInt8($0 % 251) })
            var buffer = WebSocketFrame.encode(.text, payload: payload, mask: [1, 2, 3, 4])
            buffer.append(contentsOf: [0x81]) // the start of the next frame stays in the buffer
            let frame = try #require(try WebSocketFrame.parse(&buffer, requireMask: true, maxPayload: 1 << 20))
            #expect(frame == WebSocketFrame.Frame(fin: true, opcode: .text, payload: payload), "size \(size)")
            #expect(buffer == Data([0x81]))
        }
    }

    @Test func incompleteFramesWaitForMoreBytes() throws {
        let whole = WebSocketFrame.encode(.text, payload: Data("hello".utf8), mask: [9, 8, 7, 6])
        for cut in 0..<whole.count {
            var buffer = whole.prefix(cut)
            #expect(try WebSocketFrame.parse(&buffer, requireMask: true, maxPayload: 1024) == nil, "cut at \(cut)")
            #expect(buffer.count == cut)
        }
    }

    @Test func badFramesAreRefused() {
        var unmasked = WebSocketFrame.encode(.text, payload: Data("hi".utf8))
        #expect(throws: WebSocketFrame.ParseError.unmaskedClientFrame) {
            try WebSocketFrame.parse(&unmasked, requireMask: true, maxPayload: 1024)
        }
        var large = WebSocketFrame.encode(.text, payload: Data(count: 2000), mask: [1, 1, 1, 1])
        #expect(throws: WebSocketFrame.ParseError.tooLarge(2000)) {
            try WebSocketFrame.parse(&large, requireMask: true, maxPayload: 1024)
        }
        var fragmentedPing = WebSocketFrame.encode(.ping, payload: Data(), fin: false, mask: [1, 1, 1, 1])
        #expect(throws: WebSocketFrame.ParseError.invalidControlFrame) {
            try WebSocketFrame.parse(&fragmentedPing, requireMask: true, maxPayload: 1024)
        }
        var reserved = Data([0xC1, 0x80, 0, 0, 0, 0])
        #expect(throws: WebSocketFrame.ParseError.reservedBits) {
            try WebSocketFrame.parse(&reserved, requireMask: true, maxPayload: 1024)
        }
    }
}

@Suite("Web panel messages")
struct WebMessageShapeTests {
    /// The JSON app.js and widgets.js send, verbatim.
    @Test func everythingTheBrowserSendsDecodes() throws {
        let decoder = Wire.makeDecoder()
        let decode = { (json: String) throws -> ClientMessage in try decoder.decode(ClientMessage.self, from: Data(json.utf8)) }
        let hello = try decode(#"{"hello":{"_0":{"deviceID":"web-x","deviceName":"iPad","model":"iPad","systemVersion":"Safari 26.0","appVersion":"web 0.1.0","protocolVersion":1}}}"#)
        #expect(hello == .hello(ClientHello(deviceID: "web-x", deviceName: "iPad", model: "iPad", systemVersion: "Safari 26.0",
                                            appVersion: "web 0.1.0", protocolVersion: 1)))
        #expect(try decode(#"{"subscribe":{"topics":["approvals","calendar","media","sessions","stats"]}}"#)
            == .subscribe(topics: [.approvals, .calendar, .media, .sessions, .stats]))
        #expect(try decode(#"{"decide":{"_0":{"requestID":"r1","behavior":"askOnMac"}}}"#)
            == .decide(PermissionDecision(requestID: "r1", behavior: .askOnMac)))
        #expect(try decode(#"{"ping":{"_0":1734600000000}}"#) == .ping(1_734_600_000_000))
        #expect(try decode(#"{"requestCalendarAccess":{}}"#) == .requestCalendarAccess)

        let actions: [(String, DeckAction)] = [
            (#"{"volume":{"command":{"set":{"level":0.42}}}}"#, .volume(command: .set(level: 0.42))),
            (#"{"volume":{"command":{"toggleMute":{}}}}"#, .volume(command: .toggleMute)),
            (#"{"toggleMicMute":{}}"#, .toggleMicMute),
            (#"{"media":{"command":"previous"}}"#, .media(command: .previous)),
        ]
        for (index, (json, action)) in actions.enumerated() {
            #expect(try decode(#"{"perform":{"_0":{"id":\#(index),"action":\#(json)}}}"#)
                == .perform(ActionRequest(id: UInt64(index), action: action)))
        }
    }

    /// Every button in the panel's layout sends an action the agent understands.
    @Test func everyLayoutButtonDecodes() throws {
        let layout = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: staticFolder.appendingPathComponent("layout.json"))) as? [String: Any])
        let pages = try #require(layout["pages"] as? [[String: Any]])
        var buttons = 0
        for page in pages {
            for widget in try #require(page["widgets"] as? [[String: Any]]) where widget["kind"] as? String == "button" {
                let button = try #require(widget["button"] as? [String: Any])
                let json = try JSONSerialization.data(withJSONObject: try #require(button["action"]))
                #expect(throws: Never.self, "\(button["title"] ?? "?")") {
                    try JSONDecoder().decode(DeckAction.self, from: json)
                }
                buttons += 1
            }
        }
        #expect(buttons > 20)
    }

    /// Widgets stay inside the 12 × 8 landscape and 8 × 12 portrait grids, don't overlap, and each has a factory in
    /// widgets.js.
    @Test func layoutFitsTheGrids() throws {
        let script = try String(contentsOf: staticFolder.appendingPathComponent("widgets.js"), encoding: .utf8)
        let table = try #require(script.range(of: "const FACTORIES = {").flatMap { start in
            script.range(of: "};", range: start.upperBound..<script.endIndex).map { script[start.upperBound..<$0.lowerBound] }
        })
        let known = Set(table.split(separator: ",").map {
            $0.split(separator: ":")[0].trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty })
        #expect(known.isSuperset(of: ["clock", "button", "sessions", "aiUsage"]))
        let layout = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: staticFolder.appendingPathComponent("layout.json"))) as? [String: Any])
        for page in try #require(layout["pages"] as? [[String: Any]]) {
            let name = page["name"] as? String ?? "?"
            let widgets = try #require(page["widgets"] as? [[String: Any]])
            for (key, columns, rows) in [("frame", 12, 8), ("portrait", 8, 12)] {
                var taken = Set<Int>()
                for widget in widgets {
                    #expect(known.contains(widget["kind"] as? String ?? ""), "\(name): \(widget["kind"] ?? "?")")
                    let rect = try #require(widget[key] as? [Int], "\(name): \(key) missing")
                    let (x, y, w, h) = (rect[0], rect[1], rect[2], rect[3])
                    #expect(x >= 0 && y >= 0 && w > 0 && h > 0 && x + w <= columns && y + h <= rows, "\(name) \(key) \(rect)")
                    for column in x..<x + w {
                        for row in y..<y + h {
                            #expect(taken.insert(row * columns + column).inserted, "\(name) \(key): overlap at \(column),\(row)")
                        }
                    }
                }
            }
        }
    }

    /// The Mac's screen editor offers what the panel can show: its widget kinds, icons and button colors.
    @Test func editorKnowsWhatThePanelCanShow() throws {
        let widgets = try String(contentsOf: staticFolder.appendingPathComponent("widgets.js"), encoding: .utf8)
        func table(after start: String) throws -> Substring {
            try #require(widgets.range(of: start).flatMap { begin in
                widgets.range(of: "};", range: begin.upperBound..<widgets.endIndex).map {
                    widgets[begin.upperBound..<$0.lowerBound]
                }
            })
        }
        let factories = try table(after: "const FACTORIES = {").split(separator: ",").map {
            $0.split(separator: ":")[0].trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        #expect(Set(PanelWidgetKind.all.map(\.kind)) == Set(factories))

        let colors = try table(after: "export const DECK_COLORS = {").split(separator: ",").compactMap { pair -> String? in
            let parts = pair.split(separator: ":").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \n'")) }
            return parts.count == 2 ? "\(parts[0])=\(parts[1])" : nil
        }
        #expect(PanelButton.colors.map { "\($0.name)=\($0.hex)" } == colors)

        let icons = try String(contentsOf: staticFolder.appendingPathComponent("icons.js"), encoding: .utf8)
        let names = icons.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("  '"), let end = line.dropFirst(3).firstIndex(of: "'") else { return nil }
            return String(line[line.index(line.startIndex, offsetBy: 3)..<end])
        }
        #expect(PanelButton.icons == names)
    }

    /// The shapes app.js reads.
    @Test func agentMessagesHaveTheShapesTheBrowserReads() throws {
        let encoder = Wire.makeEncoder()
        func json(_ message: AgentMessage) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: encoder.encode(message)) as? [String: Any])
        }
        #expect(try json(.nowPlaying(nil))["nowPlaying"] as? [String: Any] != nil)
        #expect((try json(.nowPlaying(nil))["nowPlaying"] as? [String: Any])?.isEmpty == true)
        #expect((try json(.goodbye(reason: "Bye"))["goodbye"] as? [String: Any])?["reason"] as? String == "Bye")
        #expect((try json(.pong(5))["pong"] as? [String: Any])?["_0"] as? Int == 5)
        #expect((try json(.layoutChanged(tag: "\"abc\""))["layoutChanged"] as? [String: Any])?["tag"] as? String == "\"abc\"")

        let start = Date(timeIntervalSince1970: 1_766_000_000)
        let event = CalendarEvent(id: "e1", title: "Standup", start: start, end: start.addingTimeInterval(900),
                                  isAllDay: false, calendar: "Work", color: "#1BADF8", location: nil)
        let calendar = try #require((try json(.calendar(CalendarSnapshot(access: .granted, events: [event])))["calendar"]
            as? [String: Any])?["_0"] as? [String: Any])
        #expect(calendar["access"] as? String == "granted")
        let first = try #require((calendar["events"] as? [[String: Any]])?.first)
        #expect(first["start"] as? Double == 1_766_000_000_000)
        #expect(first["color"] as? String == "#1BADF8")
        #expect(first["location"] == nil)
        #expect(first["calendarID"] == nil && first["alsoIn"] == nil && first["onlyIfChosen"] == nil)
        var inTwo = event
        inTwo.calendarID = "mac:A1"
        inTwo.alsoIn = ["google:jane@example.com"]
        inTwo.onlyIfChosen = true
        let both = try #require(((try json(.calendar(CalendarSnapshot(access: .granted, events: [inTwo])))["calendar"]
            as? [String: Any])?["_0"] as? [String: Any])?["events"] as? [[String: Any]])
        #expect(both.first?["calendarID"] as? String == "mac:A1")
        #expect(both.first?["alsoIn"] as? [String] == ["google:jane@example.com"])
        #expect(both.first?["onlyIfChosen"] as? Bool == true)
        // Without Google, none of its fields.
        #expect(calendar["google"] == nil && calendar["googleUpdated"] == nil)

        let withGoogle = try #require((try json(.calendar(CalendarSnapshot(
            access: .notDetermined, events: [event], google: .ok, googleAccount: "jane@example.com",
            googleUpdated: start)))["calendar"] as? [String: Any])?["_0"] as? [String: Any])
        #expect(withGoogle["google"] as? String == "ok")
        #expect(withGoogle["googleUpdated"] as? Double == 1_766_000_000_000)

        let message = MailMessage(id: "m1", thread: "t1", from: "Jane", subject: "Lunch?", date: start,
                                  url: "https://mail.google.com/mail/?authuser=jane%40example.com#inbox/t1")
        let mail = try #require((try json(.mail(MailSnapshot(state: .ok, account: "jane@example.com", unread: 3,
                                                             messages: [message], updated: start)))["mail"]
            as? [String: Any])?["_0"] as? [String: Any])
        #expect(mail["state"] as? String == "ok")
        #expect(mail["unread"] as? Int == 3)
        #expect(mail["updated"] as? Double == 1_766_000_000_000)
        let row = try #require((mail["messages"] as? [[String: Any]])?.first)
        #expect(Set(row.keys) == ["id", "thread", "from", "subject", "date", "url"])
        #expect(row["date"] as? Double == 1_766_000_000_000)
        // Before Gmail is read: no count, and the panel says so.
        let waiting = try #require((try json(.mail(MailSnapshot(state: .notConnected)))["mail"] as? [String: Any])?["_0"]
            as? [String: Any])
        #expect(waiting["unread"] == nil)
        #expect(waiting["state"] as? String == "notConnected")
        #expect(try Wire.makeDecoder().decode(ClientMessage.self, from: Data(#"{"subscribe":{"topics":["mail"]}}"#.utf8))
                == .subscribe(topics: [.mail]))
    }
}

/// Drives a real agent's web panel over loopback, the way Safari does: HTTP setup page, HTTPS API, WSS.
@Suite("Web panel end to end", .serialized)
struct WebPanelEndToEndTests {
    struct Harness {
        let agent: Agent
        let folder: URL
        let events: EventRecorder
        let web: UInt16
        let setup: UInt16
        let session: URLSession
        let pairing: WebPairing

        var panel: URL { URL(string: "https://127.0.0.1:\(web)")! }
        var setupPage: URL { URL(string: "http://127.0.0.1:\(setup)")! }

        func stop() {
            session.invalidateAndCancel()
            agent.stop()
            try? FileManager.default.removeItem(at: folder)
        }

        func get(_ path: String, from base: URL? = nil, headers: [String: String] = [:]) async throws -> (Int, [String: String], Data) {
            var request = URLRequest(url: (base ?? panel).appendingPathComponent(path))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            return try await send(request)
        }

        func post(_ path: String, json: Any, headers: [String: String] = ["Content-Type": "application/json"])
            async throws -> (Int, [String: Any]) {
            var request = URLRequest(url: panel.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (status, _, data) = try await send(request)
            return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }

        func send(_ request: URLRequest) async throws -> (Int, [String: String], Data) {
            let (data, response) = try await session.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields { headers[String(describing: name).lowercased()] = String(describing: value) }
            return (http.statusCode, headers, data)
        }
    }

    /// An agent with its own settings, certificate authority and free ports, so it never meets a real installation.
    /// Ports are picked at random; when another process has one (they're in macOS's range for outgoing connections),
    /// it tries others.
    /// `configure` can change the options and add files to the agent's folder before it starts. Google is off
    /// unless it turns it on (with a stand-in for Google). The Mac's calendars are always off: the terminal running
    /// the tests may be allowed to read them.
    static func start(configure: (inout Agent.Options, URL) throws -> Void = { _, _ in }) async throws -> Harness {
        var attempt = 0
        while true {
            attempt += 1
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-web-\(UUID().uuidString)")
            let storeURL = folder.appendingPathComponent("agent.json")
            let web = UInt16.random(in: 50_000...54_000)
            let setup = UInt16.random(in: 54_001...58_000)
            try AgentStore(url: storeURL).update {
                $0.port = UInt16.random(in: 40_000...44_000)
                $0.webPort = web
                $0.setupPort = setup
            }
            var options = Agent.Options(storeURL: storeURL, mediaEnabled: false, claudeEnabled: false,
                                        advertisedHosts: ["127.0.0.1"], webEnabled: true, webRoot: staticFolder,
                                        calendarEnabled: false, googleEnabled: false)
            try configure(&options, folder)
            let agent = try Agent(options: options)
            let events = EventRecorder()
            agent.onEvent = { events.record($0) }
            agent.start()
            let failure = try await events.first { event -> String?? in
                if case .webPanelReady = event { return .some(nil) }
                if case .webPanelFailed(let text) = event { return .some(text) }
                return nil
            }
            if let failure {
                agent.stop()
                try? FileManager.default.removeItem(at: folder)
                if attempt < 4 { continue }
                Issue.record("\(failure)")
                throw TestFailure(failure)
            }
            return try await finishStarting(agent: agent, folder: folder, events: events, web: web, setup: setup)
        }
    }

    private static func finishStarting(agent: Agent, folder: URL, events: EventRecorder, web: UInt16, setup: UInt16)
        async throws -> Harness {
        agent.startPairing(.web)
        let pairing = try await events.first { event -> WebPairing? in
            if case .webPairingOffer(let pairing) = event { return pairing }
            return nil
        }
        let authority = try LocalCertificateAuthority(url: folder.appendingPathComponent("web-ca.json"), machineName: "x")
        let session = URLSession(configuration: .ephemeral, delegate: AnchorTrust(anchor: authority.certificate),
                                 delegateQueue: nil)
        return Harness(agent: agent, folder: folder, events: events, web: web, setup: setup, session: session,
                       pairing: pairing)
    }

    @Test func setupPageServesOnlyWhatANewIPadNeeds() async throws {
        let harness = try await Self.start()
        defer { harness.stop() }

        let (status, headers, body) = try await harness.get("setup.json", from: harness.setupPage)
        #expect(status == 200)
        #expect(headers["cache-control"] == "no-store")
        let info = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(info["port"] as? Int == Int(harness.web))
        #expect(info["hosts"] as? [String] == ["127.0.0.1"])
        #expect(info["fingerprint"] as? String == harness.pairing.fingerprint)
        #expect(harness.pairing.setupURL.absoluteString.hasPrefix("http://127.0.0.1:\(harness.setup)/#"))
        #expect(harness.pairing.setupURL.fragment == harness.pairing.code.replacingOccurrences(of: "-", with: ""))

        let page = try await harness.get("", from: harness.setupPage)
        #expect(page.0 == 200)
        #expect(page.1["content-security-policy"]?.contains("connect-src 'self' https:") == true)
        #expect(String(decoding: page.2, as: UTF8.self).contains("setup.js"))
        let profile = try await harness.get("PadDeck.mobileconfig", from: harness.setupPage)
        #expect(profile.1["content-type"] == "application/x-apple-aspen-config")
        #expect(String(decoding: profile.2, as: UTF8.self).contains("com.apple.security.root"))
        // The panel, its API and its socket aren't on the plain-HTTP port.
        for path in ["app.js", "index.html", "api/ping", "ws", "layout.json"] {
            #expect(try await harness.get(path, from: harness.setupPage).0 == 404, "\(path)")
        }
    }

    @Test func panelFilesAndHeaders() async throws {
        let harness = try await Self.start()
        defer { harness.stop() }

        let (status, headers, body) = try await harness.get("")
        #expect(status == 200)
        let policy = try #require(headers["content-security-policy"])
        for part in ["default-src 'self'", "script-src 'self'", "frame-ancestors 'none'", "base-uri 'none'"] {
            #expect(policy.contains(part), "\(part)")
        }
        #expect(headers["x-content-type-options"] == "nosniff")
        #expect(headers["referrer-policy"] == "no-referrer")
        #expect(String(decoding: body, as: UTF8.self).contains("app.js"))
        let etag = try #require(headers["etag"])
        #expect(try await harness.get("", headers: ["If-None-Match": etag]).0 == 304)
        #expect(try await harness.get("app.js").1["content-type"] == "text/javascript; charset=utf-8")
        #expect(try await harness.get("missing.js").0 == 404)
        #expect(try await harness.get(".hidden").0 == 404)
        let ping = try await harness.get("api/ping")
        #expect(ping.1["access-control-allow-origin"] == "*")
    }

    @Test func pairClaimStreamAndUnpair() async throws {
        let harness = try await Self.start()
        defer { harness.stop() }
        let code = harness.pairing.code

        // Requests another site could make without asking the browser first are refused.
        #expect(try await harness.post("api/pair", json: ["code": code], headers: ["Content-Type": "text/plain"]).0 == 415)
        #expect(try await harness.post("api/pair", json: ["code": code],
                                       headers: ["Content-Type": "application/json", "Origin": "https://evil.example"]).0 == 403)
        #expect(try await harness.post("api/pair", json: ["code": "AAAA-AAAA"]).0 == 403)

        let (status, paired) = try await harness.post("api/pair", json: ["code": code.lowercased(), "name": "Test iPad", "model": "iPad"])
        #expect(status == 200)
        let token = try #require(paired["token"] as? String)
        let claim = try #require(paired["claim"] as? String)
        let deviceID = try #require(paired["deviceID"] as? String)
        #expect(deviceID.hasPrefix("web-"))
        #expect(harness.agent.store.config.devices.first?.isWeb == true)
        #expect(try await harness.post("api/pair", json: ["code": code]).0 == 403, "a code works once")

        // The Home Screen copy trades the claim for the same token, once.
        let claimed = try await harness.post("api/claim", json: ["claim": claim])
        #expect(claimed.0 == 200)
        #expect(claimed.1["token"] as? String == token)
        #expect(try await harness.post("api/claim", json: ["claim": claim]).0 == 410)

        let bearer = ["Authorization": "Bearer \(token)"]
        #expect(try await harness.get("api/session", headers: bearer).0 == 200)
        #expect(try await harness.get("api/session").0 == 401)

        // Another site can't open the socket, even with the token.
        var foreign = URLRequest(url: URL(string: "wss://127.0.0.1:\(harness.web)/ws?token=\(token)")!)
        foreign.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        let refused = harness.session.webSocketTask(with: foreign)
        refused.resume()
        await #expect(throws: (any Error).self) { _ = try await refused.receive() }

        let socket = harness.session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(harness.web)/ws?token=\(token)")!)
        socket.resume()
        let messages = SocketReader(socket)
        try await socket.send(.string(#"{"hello":{"_0":{"deviceID":"","deviceName":"Kitchen iPad","model":"iPad","systemVersion":"Safari","appVersion":"web test","protocolVersion":1}}}"#))
        let welcome = try await messages.next("welcome")
        #expect(((welcome["_0"] as? [String: Any])?["protocolVersion"] as? Int) == PadDeck.protocolVersion)
        #expect(harness.agent.store.config.devices.first?.name == "Kitchen iPad")

        try await socket.send(.string(#"{"subscribe":{"topics":["approvals","stats"]}}"#))
        let stats = try await messages.next("stats", timeout: 4)
        #expect(((stats["_0"] as? [String: Any])?["cpu"] as? [String: Any])?["usage"] != nil)
        _ = try await messages.next("sessions")

        try await socket.send(.string(#"{"perform":{"_0":{"id":7,"action":{"shell":{"command":"echo hi"}}}}}"#))
        let result = try #require(try await messages.next("actionResult")["_0"] as? [String: Any])
        #expect(result["id"] as? Int == 7)
        #expect(result["ok"] as? Bool == false, "shell commands are off unless allowed on the Mac")

        try await socket.send(.string("not json"))
        try await socket.send(.string(#"{"ping":{"_0":99}}"#))
        #expect((try await messages.next("pong")["_0"] as? Int) == 99)

        // Unpairing from the iPad ends the socket and the token.
        #expect(try await harness.post("api/unpair", json: [:] as [String: String],
                                       headers: ["Content-Type": "application/json", "Authorization": "Bearer \(token)"]).0 == 200)
        _ = try await messages.next("goodbye")
        #expect(harness.agent.store.config.devices.isEmpty)
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(try await harness.get("api/session", headers: bearer).0 == 401)
        #expect(try await harness.post("api/claim", json: ["claim": claim]).0 == 410)
    }

    /// When the Mac's screens change, open panels hear about it and fetch them, whoever wrote them.
    @Test func openPanelsGetNewScreensRightAway() async throws {
        let harness = try await Self.start()
        defer { harness.stop() }
        let (status, paired) = try await harness.post("api/pair", json: ["code": harness.pairing.code, "name": "Test iPad",
                                                                         "model": "iPad"])
        #expect(status == 200)
        let token = try #require(paired["token"] as? String)

        let (_, headers, data) = try await harness.get("layout.json")
        let builtInTag = try #require(headers["etag"])
        #expect(data == (try Data(contentsOf: staticFolder.appendingPathComponent("layout.json"))))
        #expect(try await harness.get("layout.json", headers: ["If-None-Match": builtInTag]).0 == 304)

        let socket = harness.session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(harness.web)/ws?token=\(token)")!)
        socket.resume()
        defer { socket.cancel() }
        let messages = SocketReader(socket)
        try await socket.send(.string(#"{"hello":{"_0":{"deviceID":"","deviceName":"Desk iPad","model":"iPad","systemVersion":"Safari","appVersion":"web test","protocolVersion":1}}}"#))
        let welcome = try await messages.next("welcome")
        #expect((welcome["_0"] as? [String: Any])?["layoutTag"] as? String == builtInTag)

        // The menu-bar app's editor saves.
        var layout = harness.agent.layouts.layout()
        layout.pages[0].name = "Start"
        try harness.agent.layouts.save(layout)
        let tag = try #require(try await messages.next("layoutChanged")["tag"] as? String)
        let (_, savedHeaders, saved) = try await harness.get("layout.json")
        #expect(savedHeaders["etag"] == tag)
        #expect(try PanelLayout(data: saved).pages.first?.name == "Start")

        // Another process writes the file, as the editor does while the terminal agent runs.
        layout.pages[0].name = "Desk"
        try layout.fileData().write(to: harness.folder.appendingPathComponent("layout.json"))
        let external = try await messages.next("layoutChanged", timeout: 5)
        #expect(external["tag"] as? String != tag)
        #expect(try PanelLayout(data: try await harness.get("layout.json").2).pages.first?.name == "Desk")

        try harness.agent.layouts.reset()
        #expect(try await messages.next("layoutChanged")["tag"] as? String == builtInTag)
    }

    /// The panel's page says which version of the panel's files it came with, and the welcome which one the agent
    /// serves: a panel that reconnects after PadDeck was updated sees that it runs older files, and reloads.
    @Test func panelsSeeThatPadDeckWasUpdated() async throws {
        let harness = try await Self.start { options, folder in
            // A copy of the panel's files, to change as an update would.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: staticFolder, to: folder.appendingPathComponent("Static"))
            options.webRoot = folder.appendingPathComponent("Static")
        }
        defer { harness.stop() }
        let (status, paired) = try await harness.post("api/pair", json: ["code": harness.pairing.code, "name": "Test iPad",
                                                                         "model": "iPad"])
        #expect(status == 200)
        let token = try #require(paired["token"] as? String)
        func page() async throws -> (tag: String?, etag: String?) {
            let (_, headers, data) = try await harness.get("")
            let text = String(decoding: data, as: UTF8.self)
            let start = #"<meta name="paddeck-panel" content=""#
            let tag = text.range(of: start).map { String(text[$0.upperBound...].prefix { $0 != "\"" }) }
            return (tag, headers["etag"])
        }
        func welcomeTag() async throws -> String? {
            let socket = harness.session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(harness.web)/ws?token=\(token)")!)
            socket.resume()
            defer { socket.cancel() }
            let messages = SocketReader(socket)
            try await socket.send(.string(#"{"hello":{"_0":{"deviceID":"","deviceName":"Desk iPad","model":"iPad","systemVersion":"Safari","appVersion":"web test","protocolVersion":1}}}"#))
            return (try await messages.next("welcome")["_0"] as? [String: Any])?["panelTag"] as? String
        }

        let before = try await page()
        let tag = try #require(before.tag)
        #expect(tag.count == 24 && tag.allSatisfy(\.isHexDigit))
        #expect(try await welcomeTag() == tag)

        // An update changes one of the files: the page, the same file, now comes with the new version.
        let script = harness.folder.appendingPathComponent("Static/widgets.js")
        try (try Data(contentsOf: script) + Data("\n// The next version.\n".utf8)).write(to: script)
        let after = try await page()
        let newTag = try #require(after.tag)
        #expect(newTag != tag)
        #expect(after.etag != before.etag)
        #expect(try await harness.get("", headers: ["If-None-Match": before.etag ?? ""]).0 == 200)
        #expect(try await welcomeTag() == newTag)
        // The file itself keeps the placeholder.
        let file = try String(contentsOf: harness.folder.appendingPathComponent("Static/index.html"), encoding: .utf8)
        #expect(file.contains(WebFiles.tagPlaceholder))
    }

    @Test func tooManyWrongCodesCloseThePairing() async throws {
        let harness = try await Self.start()
        defer { harness.stop() }
        for attempt in 1...10 {
            let (status, body) = try await harness.post("api/pair", json: ["code": "WRNG-CODE"])
            #expect(status == 403)
            if attempt == 10 { #expect((body["error"] as? String)?.contains("Too many") == true) }
        }
        _ = try await harness.events.first { event -> Bool? in
            if case .pairingEnded(nil) = event { return true }
            return nil
        }
        let (status, body) = try await harness.post("api/pair", json: ["code": harness.pairing.code])
        #expect(status == 403)
        #expect((body["error"] as? String)?.contains("No pairing code") == true)
    }
}

/// Trusts only the test agent's certificate authority, and checks the host name like Safari.
final class AnchorTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let anchor: SecCertificate

    init(anchor: Data) {
        self.anchor = SecCertificateCreateWithData(nil, anchor as CFData)!
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

/// Reads a WebSocket's JSON messages and hands out the next one of a given type.
final class SocketReader: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var messages: [[String: Any]] = []

    init(_ task: URLSessionWebSocketTask) {
        self.task = task
        receive()
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self, case .success(let message) = result else { return }
            if case .string(let text) = message,
               let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                self.lock.withLock { self.messages.append(object) }
            }
            self.receive()
        }
    }

    func next(_ type: String, timeout: TimeInterval = 5) async throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let message = take(type) { return message }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TestFailure("No \(type) message within \(timeout) s")
    }

    private func take(_ type: String) -> [String: Any]? {
        lock.withLock {
            guard let index = messages.firstIndex(where: { $0[type] != nil }) else { return nil }
            return messages.remove(at: index)[type] as? [String: Any] ?? [:]
        }
    }
}
