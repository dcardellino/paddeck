import Foundation
import Testing
@testable import PadDeckKit

@Suite("Framing")
struct FramingTests {
    @Test func roundTripsSeveralFramesInOneChunk() throws {
        var decoder = FrameDecoder()
        let stream = Framing.encode(Data("one".utf8)) + Framing.encode(Data()) + Framing.encode(Data("three".utf8))
        let frames = try decoder.append(stream)
        #expect(frames.map { String(decoding: $0, as: UTF8.self) } == ["one", "", "three"])
    }

    @Test func reassemblesFramesSplitAcrossChunks() throws {
        var decoder = FrameDecoder()
        let stream = Framing.encode(Data("hello, iPad".utf8)) + Framing.encode(Data("second".utf8))
        var frames: [Data] = []
        for byte in stream {
            frames += try decoder.append(Data([byte]))
        }
        #expect(frames.map { String(decoding: $0, as: UTF8.self) } == ["hello, iPad", "second"])
    }

    @Test func rejectsOversizedFrames() {
        var decoder = FrameDecoder(maxFrameSize: 8)
        #expect(throws: FrameDecoder.DecodeError.frameTooLarge(9)) {
            _ = try decoder.append(Framing.encode(Data(count: 9)))
        }
    }
}

@Suite("Wire coding")
struct WireCodingTests {
    @Test func clientMessagesRoundTrip() throws {
        let messages: [ClientMessage] = [
            .hello(ClientHello(deviceID: "dev-1", deviceName: "Desk iPad", model: "iPad13,8", systemVersion: "18.2",
                               appVersion: "0.1")),
            .subscribe(topics: [.stats, .sessions]),
            .perform(ActionRequest(id: 7, action: .keystroke(combo: KeyCombo(key: "space", modifiers: [.command])))),
            .perform(ActionRequest(id: 8, action: .volume(command: .set(level: 0.4)))),
            .decide(PermissionDecision(requestID: "r1", behavior: .deny, message: "Not now")),
            .ping(42),
        ]
        let encoder = Wire.makeEncoder()
        let decoder = Wire.makeDecoder()
        for message in messages {
            let decoded = try decoder.decode(ClientMessage.self, from: try encoder.encode(message))
            #expect(decoded == message)
        }
    }

    @Test func agentMessagesRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let stats = SystemStats(
            timestamp: now,
            cpu: CPUStats(usage: 0.25, user: 0.2, system: 0.05, cores: [0.1, 0.4]),
            memory: MemoryStats(total: 16, used: 8, app: 5, wired: 2, compressed: 1, cached: 3, swapUsed: 0,
                                pressure: .normal),
            gpu: GPUStats(name: "Apple M3", usage: 0.1),
            network: NetworkStats(interface: "en0", receivedPerSecond: 1000, sentPerSecond: 50, totalReceived: 1,
                                  totalSent: 2),
            disks: [DiskStats(name: "Macintosh HD", mountPoint: "/", total: 100, available: 40, isInternal: true)],
            battery: nil, thermal: .nominal, loadAverage: [1, 2, 3], uptime: 3600)
        let messages: [AgentMessage] = [
            .stats(stats),
            .nowPlaying(nil),
            .sessions(SessionsSnapshot(sessions: [
                AISession(id: "s1", tool: .claudeCode, project: "paddeck", cwd: "/x/paddeck", state: .working,
                          startedAt: now, updatedAt: now),
            ])),
            .pairAccepted(PairAccepted(agentID: "a", agentName: "Mac", deviceID: "dev-1", deviceKey: Data(count: 32),
                                       port: 47823, hosts: ["192.168.1.2"])),
            .goodbye(reason: "Revoked"),
        ]
        let encoder = Wire.makeEncoder()
        let decoder = Wire.makeDecoder()
        for message in messages {
            let decoded = try decoder.decode(AgentMessage.self, from: try encoder.encode(message))
            #expect(decoded == message)
        }
    }

    /// Deck actions are saved in iPad layouts, so their JSON shape must not change by accident.
    @Test func deckActionJSONIsStable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(DeckAction.openApp(bundleID: "com.apple.Terminal")), as: UTF8.self)
        #expect(json == #"{"openApp":{"bundleID":"com.apple.Terminal"}}"#)
        let combo = String(decoding: try encoder.encode(DeckAction.keystroke(combo: KeyCombo(key: "4", modifiers: [.command, .shift]))), as: UTF8.self)
        #expect(combo == #"{"keystroke":{"combo":{"key":"4","modifiers":["command","shift"]}}}"#)
    }

    @Test func unknownMessagesFailToDecodeInsteadOfCrashing() {
        let decoder = Wire.makeDecoder()
        #expect(throws: (any Error).self) {
            _ = try decoder.decode(AgentMessage.self, from: Data(#"{"hologram":{}}"#.utf8))
        }
    }
}

@Suite("Pairing link")
struct PairingLinkTests {
    let link = PairingLink(agentID: "agent-1", agentName: "Jane’s Mac & Co", hosts: ["192.168.1.20", "mac.local"],
                           port: 50123, offerID: "pair-abc123", secret: Data.random(count: 32),
                           expires: Date(timeIntervalSince1970: 1_766_000_000))

    @Test func roundTrips() throws {
        let parsed = try PairingLink(string: "  \(link.url.absoluteString)\n")
        #expect(parsed == link)
    }

    @Test func dropsPublicHosts() throws {
        var mixed = link
        mixed.hosts = ["8.8.8.8", "evil.example.com", "10.0.0.5"]
        #expect(try PairingLink(string: mixed.url.absoluteString).hosts == ["10.0.0.5"])

        var publicOnly = link
        publicOnly.hosts = ["8.8.8.8"]
        #expect(throws: PairingLink.ParseError.noAllowedHost) {
            _ = try PairingLink(string: publicOnly.url.absoluteString)
        }
    }

    @Test func rejectsShortSecretsAndForeignLinks() {
        var short = link
        short.secret = Data(count: 16)
        #expect(throws: PairingLink.ParseError.invalidField("k")) {
            _ = try PairingLink(string: short.url.absoluteString)
        }
        #expect(throws: PairingLink.ParseError.notAPairingLink) {
            _ = try PairingLink(string: "https://example.com/pair?v=1")
        }
    }

    @Test(arguments: [
        ("10.1.2.3", true), ("172.20.0.1", true), ("172.32.0.1", false), ("192.168.0.9", true),
        ("100.101.102.103", true), ("100.128.0.1", false), ("169.254.3.4", true), ("1.2.3.4", false),
        ("studio.local", true), ("studio.example.com", false), ("fd7a:115c::1", true), ("2001:db8::1", false),
    ])
    func classifiesHosts(host: String, allowed: Bool) {
        #expect(PairingLink.isAllowedHost(host) == allowed)
    }

    @Test func base64URLRoundTrips() {
        for count in 0..<40 {
            let data = Data.random(count: count)
            #expect(Data(base64URLEncoded: data.base64URLEncodedString()) == data)
        }
    }
}
