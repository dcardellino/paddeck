import Foundation
import Network
import PadDeckKit

/// Keeps a connection to the paired Mac: finds it with Bonjour (falling back to the addresses saved at pairing),
/// reconnects with backoff, and pings so a dead connection is noticed within seconds.
///
/// Network events are delivered on the main queue, so everything here runs on the main actor.
@MainActor
final class AgentLink {
    enum Status: Equatable {
        case idle
        case searching
        case connecting(String)
        case connected
        case offline(String)
    }

    var onStatus: ((Status) -> Void)?
    var onMessage: ((AgentMessage) -> Void)?
    /// Called with the address of each connection that works, so it can be tried first next time.
    var onConnectedHost: ((String) -> Void)?
    /// Called on every new connection; returns the hello and the topics to subscribe to.
    var handshake: (() -> (ClientHello, [Topic]))?

    private let mac: PairedMac
    private let key: PreSharedKey
    private var browser: NWBrowser?
    private var bonjourEndpoint: NWEndpoint?
    private var connection: PeerConnection<AgentMessage, ClientMessage>?
    private var isReady = false
    private var candidateIndex = 0
    private var failedRounds = 0
    private var retry: DispatchWorkItem?
    private var handshakeTimer: DispatchWorkItem?
    private var stallReason: String?
    private var preferredHost: String?
    private var heartbeat: Timer?
    private var pingCounter: UInt64 = 0
    private var running = false
    private(set) var status: Status = .idle {
        didSet { if status != oldValue { onStatus?(status) } }
    }

    init(mac: PairedMac, key: Data) {
        self.mac = mac
        self.key = PreSharedKey(identity: mac.deviceID, key: key)
        self.preferredHost = mac.lastHost
    }

    /// How long a connection may take to finish the TLS handshake. A Mac that accepts the connection but never
    /// answers (a firewall, or Local Network privacy blocking the agent) would otherwise hang here.
    static let handshakeTimeout: TimeInterval = 8

    func start() {
        guard !running else { return }
        running = true
        startBrowsing()
        status = .searching
        // Give Bonjour a moment to answer before trying the saved addresses.
        scheduleAttempt(after: 0.6)
    }

    func stop() {
        running = false
        retry?.cancel()
        handshakeTimer?.cancel()
        heartbeat?.invalidate()
        heartbeat = nil
        browser?.cancel()
        browser = nil
        connection?.close()
        connection = nil
        isReady = false
        status = .idle
    }

    func send(_ message: ClientMessage) {
        guard isReady else { return }
        connection?.send(message)
    }

    // MARK: Discovery

    private func startBrowsing() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: PadDeck.bonjourServiceType, domain: nil),
                                using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let match = results.first { result in
                    if case .bonjour(let txt) = result.metadata { return txt["id"] == self.mac.agentID }
                    return false
                }
                let found = self.bonjourEndpoint == nil && match != nil
                self.bonjourEndpoint = match?.endpoint
                // The Mac just appeared: try it now instead of waiting out the backoff.
                if found, self.connection == nil, self.running {
                    self.scheduleAttempt(after: 0)
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// The address that last worked, then Bonjour, then the addresses saved at pairing.
    private var candidates: [NWEndpoint] {
        var list: [NWEndpoint] = []
        func add(_ endpoint: NWEndpoint) {
            if !list.contains(endpoint) { list.append(endpoint) }
        }
        let port = NWEndpoint.Port(rawValue: mac.port)
        if let preferredHost, let port { add(.hostPort(host: NWEndpoint.Host(preferredHost), port: port)) }
        if let bonjourEndpoint { add(bonjourEndpoint) }
        for host in mac.hosts {
            if let port { add(.hostPort(host: NWEndpoint.Host(host), port: port)) }
        }
        return list
    }

    // MARK: Connecting

    private func scheduleAttempt(after delay: TimeInterval) {
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.attempt() }
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func attempt() {
        guard running, connection == nil else { return }
        let list = candidates
        guard !list.isEmpty else {
            status = .offline("No address for \(mac.name).")
            return
        }
        if candidateIndex >= list.count { candidateIndex = 0 }
        let endpoint = list[candidateIndex]
        status = .connecting(Self.describe(endpoint))

        let peer = PeerConnection<AgentMessage, ClientMessage>(
            connection: NWConnection(to: endpoint, using: SecureTransport.parameters(keys: [key])), queue: .main)
        connection = peer
        stallReason = nil
        peer.start { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, from: peer) }
        }
        handshakeTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, peer === self.connection, !self.isReady else { return }
                self.stallReason = "No answer from \(Self.describe(endpoint))"
                peer.close()
            }
        }
        handshakeTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.handshakeTimeout, execute: timer)
    }

    private func handle(_ event: PeerConnection<AgentMessage, ClientMessage>.Event,
                        from peer: PeerConnection<AgentMessage, ClientMessage>) {
        guard peer === connection else { return }
        switch event {
        case .ready:
            isReady = true
            failedRounds = 0
            handshakeTimer?.cancel()
            if case .hostPort(let host, _) = peer.connection.currentPath?.remoteEndpoint {
                let address = "\(host)"
                if PairingLink.isAllowedHost(address) {
                    preferredHost = address
                    onConnectedHost?(address)
                }
            }
            if let (hello, topics) = handshake?() {
                peer.send(.hello(hello))
                peer.send(.subscribe(topics: topics))
            }
            status = .connected
            startHeartbeat()
        case .message(let message):
            if case .pong = message { return }
            onMessage?(message)
        case .closed(let closeReason):
            let reason = closeReason ?? stallReason
            handshakeTimer?.cancel()
            let wasReady = isReady
            connection = nil
            isReady = false
            heartbeat?.invalidate()
            guard running else { return }
            if wasReady {
                // Lost an established connection: retry the same address soon.
                status = .offline(reason ?? "Connection lost")
                scheduleAttempt(after: 1)
            } else {
                candidateIndex += 1
                if candidateIndex >= candidates.count {
                    candidateIndex = 0
                    failedRounds += 1
                    status = .offline(reason ?? "\(mac.name) isn't answering")
                    scheduleAttempt(after: min(10, pow(2, Double(failedRounds - 1))))
                } else {
                    scheduleAttempt(after: 0.1)
                }
            }
        }
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: PadDeck.pingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let connection = self.connection, self.isReady else { return }
                if Date().timeIntervalSince(connection.lastReceived) > PadDeck.clientSilenceTimeout {
                    connection.close()
                    return
                }
                self.pingCounter += 1
                connection.send(.ping(self.pingCounter))
            }
        }
    }

    private static func describe(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .service(let name, _, _, _): name
        case .hostPort(let host, _): "\(host)"
        default: "\(endpoint)"
        }
    }
}
