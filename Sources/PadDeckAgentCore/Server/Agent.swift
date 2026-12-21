import AppKit
import Foundation
import Network
import PadDeckKit

/// Things the agent reports to its user interface (the menu-bar app or the command line).
public enum AgentEvent: Sendable {
    case listening(port: UInt16)
    case listenerFailed(String)
    case waitingForFirstPairing
    case clientConnected(device: String)
    case clientDisconnected(device: String, reason: String?)
    /// A pairing link for the native iPad app.
    case pairingOffer(PairingLink)
    /// A pairing code for the web panel.
    case webPairingOffer(WebPairing)
    case pairingEnded(paired: PairedDevice?)
    case devicesChanged([PairedDevice])
    /// The web panel is served at `panel`; a new iPad starts at `setup`.
    case webPanelReady(panel: URL, setup: URL)
    case webPanelFailed(String)
    /// The Google connection changed: signed in or out, or Gmail or Google Calendar started or stopped working.
    case googleChanged(GoogleStatus)
    case log(String)
}

public enum PairingKind: Sendable {
    /// The web panel in Safari.
    case web
    /// The native iPad app.
    case app
}

/// A code that lets one browser pair, shown as a QR code of `setupURL`.
public struct WebPairing: Sendable, Equatable {
    /// Formatted for reading, e.g. `K7Q2-M9XD`.
    public var code: String
    /// The setup page, with the code in the fragment, which browsers never send over the network.
    public var setupURL: URL
    public var expires: Date
    /// Short fingerprint of the agent's certificate, as the setup page shows it.
    public var fingerprint: String
}

/// The Mac side of PadDeck: accepts paired iPads, streams what they subscribe to and runs their actions.
///
/// Everything mutable lives on `queue`. The web panel's servers and pairing are in `AgentWeb.swift`.
public final class Agent: @unchecked Sendable {
    public struct Options: Sendable {
        public var storeURL: URL
        public var portOverride: UInt16?
        public var mediaEnabled: Bool
        public var claudeEnabled: Bool
        public var version: String
        /// Addresses to give the iPad when pairing, instead of this Mac's LAN, Tailscale and `.local` addresses.
        /// The simulator tests use `127.0.0.1`.
        public var advertisedHosts: [String]?
        /// Serve the web panel (HTTPS) and its setup page.
        public var webEnabled: Bool
        /// Serve the web panel's files from this folder instead of the built-in copy (for development).
        public var webRoot: URL?
        /// Codex's folder, for its plan usage: `$CODEX_HOME` or `~/.codex` by default. Nil leaves Codex out.
        public var codexHome: URL?
        /// Read this Mac's calendars (EventKit) for the panel's calendar, once macOS allows it. Off, the agent never
        /// touches them: the tests turn it off, since the terminal running them may have Calendar access.
        public var calendarEnabled: Bool
        /// Gmail and Google Calendar, once a Google account is connected (`google.json` next to `agent.json`).
        public var googleEnabled: Bool
        /// Where to reach Google. Tests point it at a local stand-in.
        public var googleEndpoints: GoogleEndpoints

        public init(storeURL: URL = AgentStore.defaultURL, portOverride: UInt16? = nil, mediaEnabled: Bool = true,
                    claudeEnabled: Bool = true, version: String = "0.1.0", advertisedHosts: [String]? = nil,
                    webEnabled: Bool = true, webRoot: URL? = nil, codexHome: URL? = Agent.defaultCodexHome,
                    calendarEnabled: Bool = true, googleEnabled: Bool = true,
                    googleEndpoints: GoogleEndpoints = .google) {
            self.storeURL = storeURL
            self.portOverride = portOverride
            self.mediaEnabled = mediaEnabled
            self.claudeEnabled = claudeEnabled
            self.version = version
            self.advertisedHosts = advertisedHosts
            self.webEnabled = webEnabled
            self.webRoot = webRoot
            self.codexHome = codexHome
            self.calendarEnabled = calendarEnabled
            self.googleEnabled = googleEnabled
            self.googleEndpoints = googleEndpoints
        }
    }

    public static var defaultCodexHome: URL { CodexUsageReader.defaultHome }

    var pairingHosts: [String] {
        options.advertisedHosts ?? HostInfo.pairingHosts()
    }

    public let queue = DispatchQueue(label: "dev.paddeck.agent")
    public let store: AgentStore
    /// The panel's screens, which the menu-bar app's editor changes.
    public let layouts: LayoutStore
    public let options: Options
    public let machine: MachineInfo
    public var onEvent: (@Sendable (AgentEvent) -> Void)?

    private var listener: NWListener?
    private var listenerRetry: DispatchWorkItem?
    var sessions: [UUID: ClientSession] = [:]
    private var pairing: PairingOffer?
    private var housekeeping: DispatchSourceTimer?
    private var housekeepingTicks = 0
    var isRunning = false

    private var statsSampler: SystemStatsSampler?
    private var statsTimer: DispatchSourceTimer?
    private var lastStats: SystemStats?

    private let media: MediaMonitor?
    private var mediaTimer: DispatchSourceTimer?
    private var lastNowPlaying: NowPlaying?
    private var lastNowPlayingSentAt = Date.distantPast
    private var lastAudio: AudioState?

    private lazy var actions = ActionRunner(allowShell: { [store] in store.config.allowShellActions }, media: media)
    public private(set) var claude: ClaudeBridge?
    private var sessionsSnapshot = SessionsSnapshot()

    private var calendarMonitor: CalendarMonitor?
    private var calendarTimer: DispatchSourceTimer?
    /// The calendars the screens' Calendar widgets show.
    private var calendarSelection = CalendarSelection.everything

    /// Gmail and Google Calendar. Nil when turned off.
    public let google: GoogleService?
    private var lastMail = MailSnapshot(state: .notConnected)
    private var googleCalendar = GoogleCalendarUpdate(state: .notConnected)

    // Web panel state, used by AgentWeb.swift.
    var certificateAuthority: LocalCertificateAuthority?
    var panelServer: WebServer?
    var setupServer: WebServer?
    /// The names and addresses in the panel's current certificate.
    var panelHosts: [String] = []
    var webPairing: WebPairingOffer?
    var webClaims: [String: WebClaim] = [:]
    var webFiles: WebFiles?
    var webRetry: DispatchWorkItem?

    public init(options: Options = Options()) throws {
        self.options = options
        self.store = try AgentStore(url: options.storeURL)
        // Its own copy of the panel's files, used only under the store's lock.
        let files = WebFiles(root: options.webRoot)
        self.layouts = LayoutStore(url: options.storeURL.deletingLastPathComponent()
            .appendingPathComponent(LayoutStore.fileName)) { files.file(named: "layout.json")?.data }
        self.machine = HostInfo.machineInfo()
        self.media = options.mediaEnabled ? MediaMonitor() : nil
        self.google = options.googleEnabled
            ? GoogleService(folder: options.storeURL.deletingLastPathComponent(), endpoints: options.googleEndpoints)
            : nil
        layouts.onChange = { [weak self] current in
            guard let self else { return }
            queue.async { [weak self] in self?.layoutChanged(current) }
        }
        google?.setHandlers(mail: { [weak self] snapshot in
            guard let self else { return }
            queue.async { [weak self] in self?.mailChanged(snapshot) }
        }, calendar: { [weak self] update in
            guard let self else { return }
            queue.async { [weak self] in self?.googleCalendarChanged(update) }
        }, status: { [weak self] status in
            guard let self else { return }
            queue.async { [weak self] in self?.emit(.googleChanged(status)) }
        })
    }

    public var port: UInt16 { options.portOverride ?? store.config.port }

    // MARK: Lifecycle

    public func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            startListener()
            startHousekeeping()
            if options.claudeEnabled { startClaudeBridge() }
            if options.webEnabled {
                startWebPanel()
                layouts.reload()
                layouts.startWatching(queue: queue)
            }
            updateCalendarSelection()
            if let google { Task { await google.start() } }
            emit(.devicesChanged(store.config.devices))
        }
    }

    public func stop() {
        queue.sync {
            isRunning = false
            listenerRetry?.cancel()
            listener?.cancel()
            listener = nil
            endPairing(paired: nil)
            for session in sessions.values { session.channel.close() }
            sessions.removeAll()
            housekeeping?.cancel()
            statsTimer?.cancel()
            mediaTimer?.cancel()
            calendarTimer?.cancel()
            claude?.stop()
            layouts.stopWatching()
            if let google { Task { await google.stop() } }
            stopWebPanel()
        }
    }

    /// Names of the iPads connected right now.
    public func connectedDevices() -> [String] {
        queue.sync { sessions.values.compactMap(\.deviceName).sorted() }
    }

    /// Installs, checks or removes the Claude Code hooks that report to this agent.
    public var hookInstaller: HookInstaller {
        let config = store.config
        return HookInstaller(port: config.hookPort, secret: config.hookSecret,
                             permissionWait: TimeInterval(max(10, config.permissionWaitSeconds)))
    }

    /// Call after installing or removing the hooks, so the iPads hear about it at once.
    public func claudeHooksChanged() {
        queue.async { [self] in claude?.hookStatusChanged() }
    }

    public func setAllowShellActions(_ allowed: Bool) {
        queue.async { [self] in
            _ = try? store.update { $0.allowShellActions = allowed }
            broadcastWelcome()
        }
    }

    // MARK: Native app listener

    private func startListener() {
        guard isRunning else { return }
        let config = store.config
        // Only native app devices use the pre-shared-key listener; web devices use the panel's HTTPS server.
        let devices = config.devices.filter { !$0.isWeb }
        guard !devices.isEmpty else {
            if config.devices.isEmpty { emit(.waitingForFirstPairing) }
            return
        }
        let parameters = SecureTransport.parameters(keys: devices.map { PreSharedKey(identity: $0.id, key: $0.key) })
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        } catch {
            emit(.listenerFailed("Could not listen on port \(port): \(error.localizedDescription)"))
            scheduleListenerRetry()
            return
        }
        let txt = NWTXTRecord(["id": config.agentID, "v": String(PadDeck.protocolVersion)])
        listener.service = NWListener.Service(name: machine.computerName, type: PadDeck.bonjourServiceType,
                                              domain: nil, txtRecord: txt.data)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready:
                self.emit(.listening(port: listener.port?.rawValue ?? self.port))
            case .failed(let error):
                self.emit(.listenerFailed("Listener failed: \(error.localizedDescription)"))
                listener.cancel()
                self.listener = nil
                self.scheduleListenerRetry()
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func scheduleListenerRetry() {
        listenerRetry?.cancel()
        let retry = DispatchWorkItem { [weak self] in self?.startListener() }
        listenerRetry = retry
        queue.asyncAfter(deadline: .now() + 5, execute: retry)
    }

    /// Picks up a changed device list. Existing app connections stay open unless `dropSessions` is set.
    private func restartListener(dropSessions: Bool = false) {
        if dropSessions {
            for session in sessions.values where session.kind == .app { session.channel.close() }
        }
        guard let old = listener else {
            startListener()
            return
        }
        listener = nil
        old.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state { self?.startListener() }
        }
        old.cancel()
    }

    private func accept(_ connection: NWConnection) {
        let peer = PeerConnection<ClientMessage, AgentMessage>(connection: connection, queue: queue)
        let session = ClientSession(channel: peer, kind: .app)
        sessions[session.id] = session
        peer.start { [weak self, weak session] event in
            guard let self, let session else { return }
            switch event {
            case .ready:
                break
            case .message(let message):
                self.handle(message, from: session)
            case .closed(let reason):
                self.sessionClosed(session, reason: reason)
            }
        }
    }

    func sessionClosed(_ session: ClientSession, reason: String?) {
        guard sessions.removeValue(forKey: session.id) != nil else { return }
        if let name = session.deviceName {
            emit(.clientDisconnected(device: name, reason: reason))
        }
        updateSamplers()
    }

    // MARK: Messages

    func handle(_ message: ClientMessage, from session: ClientSession) {
        if case .hello(let hello) = message {
            greet(session, hello: hello)
            return
        }
        guard session.deviceName != nil else { return }
        switch message {
        case .hello:
            break
        case .subscribe(let topics):
            session.topics = Set(topics)
            updateSamplers()
            sendSnapshots(to: session)
        case .perform(let request):
            actions.run(request.action) { ok, text in
                session.channel.send(.actionResult(ActionResult(id: request.id, ok: ok, message: text)))
            }
        case .decide(let decision):
            claude?.resolve(decision)
        case .ping(let value):
            session.channel.send(.pong(value))
        case .pairRequest:
            session.channel.send(.pairRejected(reason: "This iPad is already paired."))
        case .requestCalendarAccess:
            requestCalendarAccess()
        }
    }

    private func greet(_ session: ClientSession, hello: ClientHello) {
        guard hello.protocolVersion == PadDeck.protocolVersion else {
            let newer = hello.protocolVersion > PadDeck.protocolVersion ? "the Mac agent" : "the iPad app"
            session.channel.send(.goodbye(reason: "Protocol version mismatch: please update \(newer).")) { _ in
                session.channel.close()
            }
            return
        }
        let deviceID = session.authenticatedDeviceID ?? hello.deviceID
        guard let device = store.config.devices.first(where: { $0.id == deviceID }),
              device.isWeb == (session.kind == .web) else {
            session.channel.send(.goodbye(reason: "This iPad is no longer paired with this Mac.")) { _ in
                session.channel.close()
            }
            return
        }
        session.deviceID = device.id
        session.deviceName = hello.deviceName.isEmpty ? device.name : String(hello.deviceName.prefix(60))
        _ = try? store.update { config in
            if let index = config.devices.firstIndex(where: { $0.id == device.id }) {
                config.devices[index].lastSeen = Date()
                config.devices[index].name = session.deviceName ?? device.name
            }
        }
        session.channel.send(.welcome(makeWelcome()))
        emit(.clientConnected(device: session.deviceName ?? device.name))
    }

    private func makeWelcome() -> AgentWelcome {
        AgentWelcome(
            agentID: store.config.agentID, agentName: machine.computerName, agentVersion: options.version,
            machine: machine,
            capabilities: AgentCapabilities(accessibility: Keyboard.isTrusted,
                                            shellActions: store.config.allowShellActions,
                                            claudeHooks: claude?.hooksInstalled ?? false,
                                            media: media != nil),
            layoutTag: layouts.current.tag,
            panelTag: webFiles?.tag())
    }

    /// Open web panels fetch the new screens.
    private func layoutChanged(_ current: LayoutStore.Current) {
        if let problem = current.problem { emit(.log("⚠️  \(problem)")) }
        for session in sessions.values where session.kind == .web && session.deviceName != nil {
            session.channel.send(.layoutChanged(tag: current.tag))
        }
        updateCalendarSelection()
    }

    private func broadcastWelcome() {
        let welcome = makeWelcome()
        for session in sessions.values where session.deviceName != nil {
            session.channel.send(.welcome(welcome))
        }
    }

    private func sendSnapshots(to session: ClientSession) {
        if session.topics.contains(.stats), let lastStats { session.channel.send(.stats(lastStats)) }
        if session.topics.contains(.media) {
            send(nowPlaying: lastNowPlaying, to: session)
            if let lastAudio { session.channel.send(.audio(lastAudio)) }
        }
        if session.topics.contains(.sessions) || session.topics.contains(.approvals) {
            session.channel.send(.sessions(sessionsSnapshot))
        }
        if session.topics.contains(.calendar) {
            session.channel.send(.calendar(calendarSnapshot()))
        }
        if session.topics.contains(.mail) {
            session.channel.send(.mail(lastMail))
        }
    }

    private func broadcast(_ message: AgentMessage, topic: Topic) {
        for session in sessions.values where session.deviceName != nil && session.topics.contains(topic) {
            session.channel.send(message)
        }
    }

    private func send(nowPlaying: NowPlaying?, to session: ClientSession) {
        guard var nowPlaying else {
            session.channel.send(.nowPlaying(nil))
            return
        }
        // Artwork bytes go to each iPad once per track.
        if nowPlaying.artworkID == session.sentArtworkID {
            nowPlaying.artwork = nil
        } else if nowPlaying.artwork != nil {
            session.sentArtworkID = nowPlaying.artworkID
        }
        session.channel.send(.nowPlaying(nowPlaying))
    }

    // MARK: Sampling

    func wants(_ topic: Topic) -> Bool {
        sessions.values.contains { $0.deviceName != nil && $0.topics.contains(topic) }
    }

    func updateSamplers() {
        if wants(.stats) {
            if statsTimer == nil {
                let sampler = statsSampler ?? SystemStatsSampler()
                statsSampler = sampler
                _ = sampler.sample() // primes the CPU and network deltas
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(50))
                timer.setEventHandler { [weak self] in
                    guard let self, let sampler = self.statsSampler else { return }
                    let stats = sampler.sample()
                    self.lastStats = stats
                    self.broadcast(.stats(stats), topic: .stats)
                }
                statsTimer = timer
                timer.resume()
            }
        } else {
            statsTimer?.cancel()
            statsTimer = nil
        }

        if wants(.media) {
            if mediaTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
                timer.setEventHandler { [weak self] in self?.pollMedia() }
                mediaTimer = timer
                timer.resume()
            }
        } else {
            mediaTimer?.cancel()
            mediaTimer = nil
        }

        if wants(.calendar) {
            if calendarTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(2))
                timer.setEventHandler { [weak self] in self?.publishCalendar() }
                calendarTimer = timer
                timer.resume()
            }
        } else {
            calendarTimer?.cancel()
            calendarTimer = nil
        }

        google?.setInterest(mail: wants(.mail), calendar: wants(.calendar))
    }

    private func pollMedia() {
        let audio = AudioControl.currentState()
        if audio != lastAudio {
            lastAudio = audio
            broadcast(.audio(audio), topic: .media)
        }
        guard let media else { return }
        Task { @MainActor [self] in
            let sample = media.sample()
            queue.async { self.publish(nowPlaying: sample) }
        }
    }

    private func publish(nowPlaying sample: NowPlaying?) {
        let now = Date()
        if let sample, let previous = lastNowPlaying, Self.sameTrackState(sample, previous),
           now.timeIntervalSince(lastNowPlayingSentAt) < 15 {
            lastNowPlaying = sample
            return
        }
        if sample == nil && lastNowPlaying == nil { return }
        lastNowPlaying = sample
        lastNowPlayingSentAt = now
        for session in sessions.values where session.deviceName != nil && session.topics.contains(.media) {
            send(nowPlaying: sample, to: session)
        }
    }

    /// Same track and play state, with the position where the previous sample predicts it (no seek).
    static func sameTrackState(_ a: NowPlaying, _ b: NowPlaying) -> Bool {
        guard a.title == b.title, a.artist == b.artist, a.isPlaying == b.isPlaying, a.artworkID == b.artworkID,
              a.player == b.player else { return false }
        guard let elapsedA = a.elapsed, let elapsedB = b.elapsed else { return true }
        let predicted = elapsedB + (b.isPlaying ? a.sampledAt.timeIntervalSince(b.sampledAt) : 0)
        return abs(predicted - elapsedA) < 2.5
    }

    // MARK: Calendar

    private var calendar: CalendarMonitor {
        if let calendarMonitor { return calendarMonitor }
        let monitor = CalendarMonitor()
        monitor.onChange = { [weak self] in
            guard let self else { return }
            self.queue.async { self.publishCalendar() }
        }
        calendarMonitor = monitor
        return monitor
    }

    /// The most events an iPad gets: plenty for the rest of today and tomorrow, in every widget.
    static let eventLimit = 60

    private func calendarSnapshot() -> CalendarSnapshot {
        let now = Date()
        // Without the Mac's calendars, the panel shows Google's alone, or says the Mac's aren't available.
        var snapshot = options.calendarEnabled ? calendar.snapshot(now: now, selection: calendarSelection)
            : CalendarSnapshot(access: .denied)
        let google = googleCalendar
        snapshot.google = self.google == nil ? nil : google.state
        snapshot.googleAccount = google.account
        snapshot.googleUpdated = google.updated
        snapshot.googleProblem = google.problem
        snapshot.events = Self.merge(snapshot.events, google.events, now: now)
        return snapshot
    }

    /// The Mac's events and Google's, earliest first. An event in two calendars (the same account added to the
    /// Mac's Calendar too, or one meeting in two calendars) is shown once, with the other calendar in `alsoIn`, so
    /// a widget showing either one shows it.
    static func merge(_ mac: [CalendarEvent], _ google: [CalendarEvent], now: Date,
                      limit: Int = eventLimit) -> [CalendarEvent] {
        let calendar = Calendar.current
        var seen: [String: Int] = [:]
        var merged: [CalendarEvent] = []
        for event in mac + google where event.end > now {
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // EventKit ends an all-day event a second before midnight; Google at midnight.
            let key = event.isAllDay ? "\(title)|day|\(calendar.startOfDay(for: event.start).timeIntervalSince1970)"
                : "\(title)|\(event.start.timeIntervalSince1970)|\(event.end.timeIntervalSince1970)"
            guard let index = seen[key] else {
                seen[key] = merged.count
                merged.append(event)
                continue
            }
            if let other = event.calendarID, other != merged[index].calendarID,
               merged[index].alsoIn?.contains(other) != true {
                merged[index].alsoIn = (merged[index].alsoIn ?? []) + [other]
            }
            // In a calendar "All calendars" shows, too.
            if event.onlyIfChosen != true { merged[index].onlyIfChosen = nil }
        }
        return Array(merged.sorted { $0.start < $1.start }.prefix(limit))
    }

    /// Reads what the screens' Calendar widgets show, after the screens changed.
    private func updateCalendarSelection() {
        let selection = CalendarSelection(layouts.layout())
        guard selection != calendarSelection else { return }
        calendarSelection = selection
        google?.setCalendarSelection(selection)
        publishCalendar()
    }

    /// Asks macOS whether PadDeck may read this Mac's calendars, for the screen editor's button: macOS shows its
    /// prompt, unless it was answered before. Returns once it's answered.
    public func requestMacCalendarAccess() async -> CalendarAccess {
        await withCheckedContinuation { (continuation: CheckedContinuation<CalendarAccess, Never>) in
            queue.async { [self] in
                guard options.calendarEnabled else { return continuation.resume(returning: .unavailable) }
                let monitor = calendar
                guard monitor.access == .notDetermined else { return continuation.resume(returning: monitor.access) }
                emit(.log("The screen editor asked to show this Mac's calendars; macOS asks for permission."))
                monitor.requestAccess { [weak self] _ in
                    guard let self else { return continuation.resume(returning: monitor.access) }
                    queue.async {
                        self.publishCalendar()
                        continuation.resume(returning: monitor.access)
                    }
                }
            }
        }
    }

    /// The calendars a Calendar widget can show, for the screen editor. Never asks macOS for calendar access.
    public func calendarChoices() async -> CalendarChoices {
        var choices = await withCheckedContinuation { (continuation: CheckedContinuation<CalendarChoices, Never>) in
            queue.async { [self] in
                guard options.calendarEnabled else {
                    return continuation.resume(returning: CalendarChoices(macAccess: .unavailable))
                }
                let monitor = calendar
                continuation.resume(returning: CalendarChoices(calendars: monitor.choices(), macAccess: monitor.access))
            }
        }
        if let google {
            let list = await google.calendarChoices()
            choices.calendars += list.calendars
            choices.google = list.state
            choices.googleAccount = list.account
            choices.googleProblem = list.problem
        }
        return choices
    }

    private func googleCalendarChanged(_ update: GoogleCalendarUpdate) {
        guard update != googleCalendar else { return }
        googleCalendar = update
        publishCalendar()
    }

    private func mailChanged(_ snapshot: MailSnapshot) {
        guard snapshot != lastMail else { return }
        lastMail = snapshot
        broadcast(.mail(snapshot), topic: .mail)
    }

    private func publishCalendar() {
        guard wants(.calendar) else { return }
        broadcast(.calendar(calendarSnapshot()), topic: .calendar)
    }

    private func requestCalendarAccess() {
        guard options.calendarEnabled, calendar.access == .notDetermined else {
            publishCalendar()
            return
        }
        emit(.log("An iPad asked to show this Mac's calendar; macOS asks for permission."))
        calendar.requestAccess { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.publishCalendar() }
        }
    }

    // MARK: Housekeeping

    private func startHousekeeping() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            for session in self.sessions.values
            where now.timeIntervalSince(session.channel.lastReceived) > PadDeck.agentSilenceTimeout {
                session.channel.close()
            }
            if let pairing = self.pairing, now > pairing.expires {
                self.emit(.log("The pairing code expired."))
                self.endPairing(paired: nil)
            }
            if let offer = self.webPairing, now > offer.expires {
                self.emit(.log("The pairing code expired."))
                self.endPairing(paired: nil)
            }
            self.webClaims = self.webClaims.filter { $0.value.expires > now }
            self.housekeepingTicks += 1
            if self.housekeepingTicks % 6 == 0 { self.refreshPanelCertificateIfNeeded() }
        }
        housekeeping = timer
        timer.resume()
    }

    // MARK: Pairing

    /// Opens pairing for five minutes: a code for the web panel, or a link for the native app's QR scanner.
    public func startPairing(_ kind: PairingKind = .web) {
        queue.async { [self] in
            endPairing(paired: nil)
            switch kind {
            case .web: startWebPairing()
            case .app: startAppPairing()
            }
        }
    }

    public func cancelPairing() {
        queue.async { [self] in endPairing(paired: nil) }
    }

    func endPairing(paired: PairedDevice?) {
        var ended = false
        if let offer = pairing {
            pairing = nil
            offer.listener?.cancel()
            ended = true
        }
        if webPairing != nil {
            webPairing = nil
            ended = true
        }
        if ended { emit(.pairingEnded(paired: paired)) }
    }

    private func startAppPairing() {
        let offer = PairingOffer(offerID: randomIdentifier(prefix: "pair-", length: 10),
                                 secret: Data.random(count: PadDeck.keyLength),
                                 expires: Date().addingTimeInterval(PadDeck.pairingLifetime))
        let parameters = SecureTransport.parameters(keys: [PreSharedKey(identity: offer.offerID, key: offer.secret)])
        guard let listener = try? NWListener(using: parameters) else {
            emit(.log("Could not open the pairing listener."))
            return
        }
        offer.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.acceptPairing(connection, offer: offer) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.pairing === offer else { return }
            switch state {
            case .ready:
                guard let port = listener.port?.rawValue else { return }
                let link = PairingLink(agentID: self.store.config.agentID, agentName: self.machine.computerName,
                                       hosts: self.pairingHosts, port: port, offerID: offer.offerID,
                                       secret: offer.secret, expires: offer.expires)
                offer.link = link
                self.emit(.pairingOffer(link))
            case .failed(let error):
                self.emit(.log("Pairing listener failed: \(error.localizedDescription)"))
                self.endPairing(paired: nil)
            default:
                break
            }
        }
        pairing = offer
        listener.start(queue: queue)
    }

    private func acceptPairing(_ connection: NWConnection, offer: PairingOffer) {
        guard pairing === offer, Date() < offer.expires else {
            connection.cancel()
            return
        }
        let peer = PeerConnection<ClientMessage, AgentMessage>(connection: connection, queue: queue)
        peer.start { [weak self] event in
            guard let self else { return }
            switch event {
            case .message(.pairRequest(let request)):
                self.completePairing(request, peer: peer, offer: offer)
            case .message:
                peer.send(.pairRejected(reason: "Expected a pairing request.")) { _ in peer.close() }
            case .ready, .closed:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + 20) { peer.close() }
    }

    private func completePairing(_ request: PairRequest, peer: PeerConnection<ClientMessage, AgentMessage>,
                                 offer: PairingOffer) {
        guard pairing === offer else {
            peer.send(.pairRejected(reason: "This pairing code was already used. Make a new one on the Mac.")) { _ in
                peer.close()
            }
            return
        }
        let name = request.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = PairedDevice(id: randomIdentifier(prefix: "dev-"), key: Data.random(count: PadDeck.keyLength),
                                  name: name.isEmpty ? "iPad" : String(name.prefix(60)),
                                  model: String(request.model.prefix(40)), pairedAt: Date())
        do {
            try store.update { $0.devices.append(device) }
        } catch {
            peer.send(.pairRejected(reason: "The Mac could not save the pairing: \(error.localizedDescription)")) { _ in
                peer.close()
            }
            return
        }
        let accepted = PairAccepted(agentID: store.config.agentID, agentName: machine.computerName,
                                    deviceID: device.id, deviceKey: device.key, port: port,
                                    hosts: pairingHosts)
        peer.send(.pairAccepted(accepted)) { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 1) { peer.close() }
        }
        emit(.log("Paired with \(device.name)."))
        endPairing(paired: device)
        emit(.devicesChanged(store.config.devices))
        restartListener()
    }

    /// Unpairs an iPad. Its connections close; for the native app, the other iPads reconnect by themselves.
    public func revoke(deviceID: String) {
        queue.async { [self] in revokeNow(deviceID: deviceID) }
    }

    func revokeNow(deviceID: String) {
        let wasAppDevice = store.config.devices.first { $0.id == deviceID }.map { !$0.isWeb } ?? false
        let affected = sessions.values.filter { $0.deviceID == deviceID }
        for session in affected {
            session.channel.send(.goodbye(reason: "This iPad was unpaired on the Mac."))
        }
        _ = try? store.update { $0.devices.removeAll { $0.id == deviceID } }
        webClaims = webClaims.filter { $0.value.deviceID != deviceID }
        emit(.devicesChanged(store.config.devices))
        queue.asyncAfter(deadline: .now() + 0.3) { [self] in
            for session in affected { session.channel.close() }
            if wasAppDevice { restartListener(dropSessions: true) }
        }
    }

    // MARK: Claude Code

    private func startClaudeBridge() {
        let config = store.config
        let bridge = ClaudeBridge(port: config.hookPort, secret: config.hookSecret,
                                  permissionWait: TimeInterval(max(10, config.permissionWaitSeconds)), queue: queue,
                                  usageURL: options.storeURL.deletingLastPathComponent().appendingPathComponent("usage.json"),
                                  codexHome: options.codexHome)
        bridge.onChange = { [weak self] snapshot in
            guard let self else { return }
            self.sessionsSnapshot = snapshot
            for session in self.sessions.values where session.deviceName != nil
                && (session.topics.contains(.sessions) || session.topics.contains(.approvals)) {
                session.channel.send(.sessions(snapshot))
            }
        }
        bridge.onLog = { [weak self] text in self?.emit(.log(text)) }
        bridge.hasApprovers = { [weak self] in self?.wants(.approvals) ?? false }
        do {
            try bridge.start()
            claude = bridge
            sessionsSnapshot = bridge.snapshot
        } catch {
            emit(.log("Claude Code bridge unavailable: \(error.localizedDescription)"))
        }
    }

    func emit(_ event: AgentEvent) {
        onEvent?(event)
    }
}

/// An open pairing window for the native app.
final class PairingOffer: @unchecked Sendable {
    let offerID: String
    let secret: Data
    let expires: Date
    var listener: NWListener?
    var link: PairingLink?

    init(offerID: String, secret: Data, expires: Date) {
        self.offerID = offerID
        self.secret = secret
        self.expires = expires
    }
}
