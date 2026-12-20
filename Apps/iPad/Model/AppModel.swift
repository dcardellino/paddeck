import Foundation
import PadDeckKit
import SwiftUI
import UIKit

/// A fixed-size history for sparklines.
struct History: Equatable {
    let capacity: Int
    private(set) var values: [Double] = []

    init(capacity: Int = 120) {
        self.capacity = capacity
    }

    mutating func append(_ value: Double) {
        values.append(value)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }
}

/// Live system stats. Separate from the other stores so a stats tick only redraws stats widgets.
@MainActor
final class LiveStats: ObservableObject {
    @Published private(set) var stats: SystemStats?
    @Published private(set) var cpu = History()
    @Published private(set) var memory = History()
    @Published private(set) var gpu = History()
    @Published private(set) var received = History()
    @Published private(set) var sent = History()

    func apply(_ sample: SystemStats) {
        stats = sample
        cpu.append(sample.cpu.usage)
        memory.append(sample.memory.usage)
        gpu.append(sample.gpu?.usage ?? 0)
        received.append(sample.network.receivedPerSecond)
        sent.append(sample.network.sentPerSecond)
    }

    func reset() {
        stats = nil
        cpu = History()
        memory = History()
        gpu = History()
        received = History()
        sent = History()
    }
}

@MainActor
final class LiveMedia: ObservableObject {
    @Published private(set) var nowPlaying: NowPlaying?
    @Published private(set) var artwork: UIImage?
    @Published private(set) var audio: AudioState?
    private var artworkID: String?

    func apply(_ value: NowPlaying?) {
        nowPlaying = value
        guard let value else {
            artwork = nil
            artworkID = nil
            return
        }
        // The Mac sends artwork bytes once per track.
        if let data = value.artwork {
            artwork = UIImage(data: data)
            artworkID = value.artworkID
        } else if value.artworkID != artworkID {
            artwork = nil
            artworkID = nil
        }
    }

    func apply(_ value: AudioState) {
        audio = value
    }
}

@MainActor
final class LiveSessions: ObservableObject {
    @Published private(set) var snapshot = SessionsSnapshot()

    func apply(_ value: SessionsSnapshot) {
        snapshot = value
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var isError: Bool
}

/// The app's state: pairing, connection, layout, settings and the live stores.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var mac: PairedMac?
    @Published private(set) var status: AgentLink.Status = .idle
    @Published private(set) var welcome: AgentWelcome?
    @Published var layout: PanelLayout {
        didSet { LayoutStore.save(layout) }
    }
    @Published var currentPageID: UUID? {
        didSet {
            guard currentPageID != oldValue else { return }
            UserDefaults.standard.set(currentPage?.name, forKey: "page")
            updateSubscriptions()
        }
    }
    @Published var toast: Toast?
    @Published var pendingLink: PairingLink?
    @Published var approvalsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(approvalsEnabled, forKey: "approvalsEnabled")
            updateSubscriptions()
        }
    }
    @Published var keepAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: "keepAwake")
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
    }
    @Published var deviceName: String {
        didSet { UserDefaults.standard.set(deviceName, forKey: "deviceName") }
    }

    let stats = LiveStats()
    let media = LiveMedia()
    let sessions = LiveSessions()

    private var link: AgentLink?
    /// Prompts answered here, hidden until the Mac's next snapshot drops them.
    @Published private var answeredPrompts: Set<String> = []
    private var staleReset: Task<Void, Never>?
    private var nextActionID: UInt64 = 1
    private var actionCallbacks: [UInt64: (ActionResult) -> Void] = [:]
    private var subscribedTopics: [Topic] = []

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["approvalsEnabled": true, "keepAwake": true])
        approvalsEnabled = defaults.bool(forKey: "approvalsEnabled")
        keepAwake = defaults.bool(forKey: "keepAwake")
        deviceName = defaults.string(forKey: "deviceName") ?? DeviceInfo.defaultName
        #if DEBUG
        // UI tests launch with `-PadDeckReset YES` to start unpaired with the default pages.
        if defaults.bool(forKey: "PadDeckReset") {
            if let data = defaults.data(forKey: "pairedMac"),
               let saved = try? JSONDecoder().decode(PairedMac.self, from: data) {
                Keychain.delete(account: saved.agentID)
            }
            defaults.removeObject(forKey: "pairedMac")
            LayoutStore.reset()
        }
        #endif
        layout = LayoutStore.load()
        if let data = defaults.data(forKey: "pairedMac"),
           let saved = try? JSONDecoder().decode(PairedMac.self, from: data),
           Keychain.load(account: saved.agentID) != nil {
            mac = saved
        }
        // The page from last time, or one named with the `-page` launch argument.
        let pageName = defaults.string(forKey: "page")
        currentPageID = (layout.pages.first { $0.name == pageName } ?? layout.pages.first)?.id
    }

    var currentPage: DeckPage? {
        layout.pages.first { $0.id == currentPageID } ?? layout.pages.first
    }

    // MARK: Lifecycle

    func becameActive() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake
        connect()
    }

    func wentToBackground() {
        link?.stop()
        link = nil
    }

    private func connect() {
        guard link == nil, let mac, let key = Keychain.load(account: mac.agentID) else { return }
        let link = AgentLink(mac: mac, key: key)
        link.onStatus = { [weak self] status in self?.linkStatusChanged(status) }
        link.onMessage = { [weak self] message in self?.handle(message) }
        link.onConnectedHost = { [weak self] host in self?.remember(host: host) }
        link.handshake = { [weak self] in
            guard let self else { return (ClientHello(deviceID: "", deviceName: "", model: "", systemVersion: "", appVersion: ""), []) }
            self.subscribedTopics = self.wantedTopics()
            return (self.hello(for: mac), self.subscribedTopics)
        }
        self.link = link
        link.start()
    }

    private func linkStatusChanged(_ newStatus: AgentLink.Status) {
        status = newStatus
        staleReset?.cancel()
        guard newStatus != .connected else { return }
        // Answers to buttons pressed on the lost connection won't come.
        actionCallbacks.removeAll()
        // Keep showing the last values through a short blip, then stop pretending they are live.
        staleReset = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled, !self.isConnected else { return }
            self.clearLiveData()
        }
    }

    private func clearLiveData() {
        stats.reset()
        media.apply(nil as NowPlaying?)
        sessions.apply(SessionsSnapshot())
    }

    private func hello(for mac: PairedMac) -> ClientHello {
        ClientHello(deviceID: mac.deviceID, deviceName: deviceName, model: DeviceInfo.model,
                    systemVersion: DeviceInfo.systemVersion, appVersion: DeviceInfo.appVersion)
    }

    // MARK: Pairing

    func pair(using pairingLink: PairingLink) async throws {
        let request = PairRequest(deviceName: deviceName, model: DeviceInfo.model,
                                  systemVersion: DeviceInfo.systemVersion, appVersion: DeviceInfo.appVersion)
        let (accepted, workingHost) = try await PairingClient.pair(using: pairingLink, request: request)
        try Keychain.save(accepted.deviceKey, account: accepted.agentID)
        if let old = mac, old.agentID != accepted.agentID { Keychain.delete(account: old.agentID) }
        // Addresses from the link come first: one of them just worked.
        var hosts = pairingLink.hosts
        for host in accepted.hosts where !hosts.contains(host) && PairingLink.isAllowedHost(host) { hosts.append(host) }
        let paired = PairedMac(agentID: accepted.agentID, name: accepted.agentName, deviceID: accepted.deviceID,
                               hosts: hosts, port: accepted.port, pairedAt: Date(), lastHost: workingHost)
        save(paired)
        link?.stop()
        link = nil
        clearLiveData()
        mac = paired
        pendingLink = nil
        connect()
    }

    private func save(_ paired: PairedMac) {
        if let data = try? JSONEncoder().encode(paired) {
            UserDefaults.standard.set(data, forKey: "pairedMac")
        }
    }

    private func remember(host: String) {
        guard var mac, mac.lastHost != host else { return }
        mac.lastHost = host
        self.mac = mac
        save(mac)
    }

    func forgetMac() {
        link?.stop()
        link = nil
        if let mac { Keychain.delete(account: mac.agentID) }
        UserDefaults.standard.removeObject(forKey: "pairedMac")
        mac = nil
        welcome = nil
        status = .idle
        clearLiveData()
    }

    func handleOpenURL(_ url: URL) {
        do {
            pendingLink = try PairingLink(string: url.absoluteString)
        } catch {
            show("That link isn't a PadDeck pairing link.", isError: true)
        }
    }

    // MARK: Messages

    private func handle(_ message: AgentMessage) {
        switch message {
        case .welcome(let value):
            welcome = value
        case .stats(let value):
            stats.apply(value)
        case .nowPlaying(let value):
            media.apply(value)
        case .audio(let value):
            media.apply(value)
        case .sessions(let value):
            sessions.apply(value)
            answeredPrompts.formIntersection(value.permissions.map(\.id))
        case .actionResult(let result):
            actionCallbacks.removeValue(forKey: result.id)?(result)
            if !result.ok { show(result.message ?? "The Mac couldn't do that.", isError: true) }
        case .notice(let notice):
            show(notice.text, isError: notice.level == .error)
        case .goodbye(let reason):
            show(reason, isError: true)
        case .pong, .pairAccepted, .pairRejected:
            break
        case .layoutChanged:
            // The app has its own layout; the agent's screens are for the web panel.
            break
        case .calendar:
            // The app reads the iPad's own calendars; the Mac's are for the web panel.
            break
        case .mail:
            // Gmail is for the web panel; the app doesn't subscribe to it.
            break
        }
    }

    // MARK: Commands

    var isConnected: Bool { status == .connected }

    func perform(_ action: DeckAction, completion: ((ActionResult) -> Void)? = nil) {
        guard isConnected else {
            show("Not connected to the Mac.", isError: true)
            completion?(ActionResult(id: 0, ok: false))
            return
        }
        let id = nextActionID
        nextActionID += 1
        if let completion { actionCallbacks[id] = completion }
        link?.send(.perform(ActionRequest(id: id, action: action)))
    }

    /// Permission prompts to show: only while this iPad answers them, and not ones it has just answered.
    func openPrompts(in snapshot: SessionsSnapshot) -> [PermissionRequest] {
        guard approvalsEnabled, isConnected else { return [] }
        return snapshot.permissions.filter { !answeredPrompts.contains($0.id) }
    }

    func decide(_ request: PermissionRequest, _ behavior: PermissionBehavior) {
        answeredPrompts.insert(request.id)
        link?.send(.decide(PermissionDecision(requestID: request.id, behavior: behavior,
                                              message: behavior == .deny ? "Denied on the iPad." : nil)))
    }

    private func wantedTopics() -> [Topic] {
        var topics = currentPage?.topics ?? []
        if approvalsEnabled { topics.insert(.approvals) }
        return topics.sorted { $0.rawValue < $1.rawValue }
    }

    func updateSubscriptions() {
        let topics = wantedTopics()
        guard topics != subscribedTopics else { return }
        subscribedTopics = topics
        link?.send(.subscribe(topics: topics))
    }

    func show(_ text: String, isError: Bool = false) {
        let toast = Toast(text: text, isError: isError)
        self.toast = toast
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self?.toast == toast { self?.toast = nil }
        }
    }

    func resetLayout() {
        layout = .standard
        currentPageID = layout.pages.first?.id
    }
}
