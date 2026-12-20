import Foundation
import Network
import PadDeckKit
import Security

/// A web pairing code waiting to be typed or scanned.
final class WebPairingOffer: @unchecked Sendable {
    /// Without the dash, e.g. `K7Q2M9XD`.
    let code: String
    let expires: Date
    /// Wrong guesses allowed before the code closes.
    var attemptsLeft = 10

    init(code: String, expires: Date) {
        self.code = code
        self.expires = expires
    }
}

/// Lets the Home Screen copy of the panel pick up the token of the Safari tab that paired: the two don't share storage.
struct WebClaim: Sendable {
    let deviceID: String
    let expires: Date
}

/// The web panel: an HTTPS server for the panel itself and a plain HTTP server for the setup page, which hands out the
/// certificate a new iPad has to trust first. Browsers pair with a one-time code and then use a bearer token.
extension Agent {
    static let pairingCodeAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    static let claimLifetime: TimeInterval = 24 * 3600

    static let panelHeaders: [String: String] = [
        "Content-Security-Policy": "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            + "img-src 'self' data: https:; connect-src 'self' wss: https://api.open-meteo.com; base-uri 'none'; "
            + "form-action 'none'; frame-ancestors 'none'",
        "X-Content-Type-Options": "nosniff",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
        "Cache-Control": "no-cache",
    ]

    static let setupHeaders: [String: String] = [
        "Content-Security-Policy": "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            + "img-src 'self' data:; connect-src 'self' https:; base-uri 'none'; form-action 'none'; "
            + "frame-ancestors 'none'",
        "X-Content-Type-Options": "nosniff",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
        "Cache-Control": "no-cache",
    ]

    static let setupFiles: Set<String> = ["setup.html", "setup.js", "app.css", "icon-180.png"]

    // MARK: Servers

    func startWebPanel() {
        let url = options.storeURL.deletingLastPathComponent().appendingPathComponent("web-ca.json")
        do {
            certificateAuthority = try LocalCertificateAuthority(url: url, machineName: machine.computerName)
        } catch {
            emit(.webPanelFailed("The web panel's certificate could not be created: \(error.localizedDescription)"))
            return
        }
        let files = WebFiles(root: options.webRoot)
        webFiles = files
        if files.directory == nil { emit(.log("⚠️  The web panel's files are missing from this build.")) }
        startSetupServer()
        startPanelServer()
    }

    func stopWebPanel() {
        webRetry?.cancel()
        panelServer?.stop()
        panelServer = nil
        setupServer?.stop()
        setupServer = nil
    }

    /// The names and addresses the panel's certificate covers.
    func webCertificateHosts() -> [String] {
        var hosts: [String] = []
        if let local = HostInfo.localHostName { hosts.append(local) }
        hosts += HostInfo.reachableIPv4Addresses()
        hosts += options.advertisedHosts ?? []
        hosts += ["localhost", "127.0.0.1"]
        var seen = Set<String>()
        return hosts.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Hosts the setup page tries for the panel, best first: the `.local` name survives address changes.
    var setupHosts: [String] {
        if let advertised = options.advertisedHosts { return advertised }
        var hosts = HostInfo.reachableIPv4Addresses()
        if let local = HostInfo.localHostName { hosts.insert(local, at: 0) }
        return hosts
    }

    /// The setup page, by IP address, so the QR code works where `.local` names don't resolve.
    var setupBaseURL: URL {
        let host = options.advertisedHosts?.first ?? HostInfo.reachableIPv4Addresses().first
            ?? HostInfo.localHostName ?? "127.0.0.1"
        return URL(string: "http://\(host):\(store.config.setupPort)/") ?? URL(string: "http://127.0.0.1/")!
    }

    var panelBaseURL: URL {
        let host = options.advertisedHosts?.first ?? HostInfo.localHostName
            ?? HostInfo.reachableIPv4Addresses().first ?? "127.0.0.1"
        return URL(string: "https://\(host):\(store.config.webPort)/") ?? URL(string: "https://127.0.0.1/")!
    }

    func startPanelServer() {
        guard isRunning, panelServer == nil, let ca = certificateAuthority else { return }
        let hosts = webCertificateHosts()
        let identity: SecIdentity
        do {
            identity = try ca.serverIdentity(for: hosts)
        } catch {
            emit(.webPanelFailed("The web panel's certificate could not be issued: \(error.localizedDescription)"))
            return
        }
        let server = WebServer(port: store.config.webPort, identity: identity, queue: queue) { [weak self] request in
            guard let self else { return .response(.text("Unavailable", status: 503)) }
            return self.handlePanelRequest(request)
        }
        server.onStateChange = { [weak self, weak server] state in
            guard let self, let server, self.panelServer === server else { return }
            switch state {
            case .ready:
                self.panelHosts = hosts
                self.emit(.webPanelReady(panel: self.panelBaseURL, setup: self.setupBaseURL))
            case .failed(let error):
                self.emit(.webPanelFailed("The web panel can't use port \(server.port): \(error.localizedDescription)"))
                server.stop()
                self.panelServer = nil
                self.scheduleWebRetry()
            default:
                break
            }
        }
        do {
            try server.start()
            panelServer = server
        } catch {
            emit(.webPanelFailed("The web panel can't use port \(server.port): \(error.localizedDescription)"))
            scheduleWebRetry()
        }
    }

    func startSetupServer() {
        guard isRunning, setupServer == nil else { return }
        let server = WebServer(port: store.config.setupPort, identity: nil, queue: queue) { [weak self] request in
            guard let self else { return .response(.text("Unavailable", status: 503)) }
            return self.handleSetupRequest(request)
        }
        server.onStateChange = { [weak self, weak server] state in
            guard let self, let server, self.setupServer === server else { return }
            if case .failed(let error) = state {
                self.emit(.webPanelFailed("The setup page can't use port \(server.port): \(error.localizedDescription)"))
                server.stop()
                self.setupServer = nil
                self.scheduleWebRetry()
            }
        }
        do {
            try server.start()
            setupServer = server
        } catch {
            emit(.webPanelFailed("The setup page can't use port \(server.port): \(error.localizedDescription)"))
            scheduleWebRetry()
        }
    }

    func scheduleWebRetry() {
        webRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.startPanelServer()
            self.startSetupServer()
        }
        webRetry = work
        queue.asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Issues a new certificate when this Mac's addresses changed (another network, a new DHCP lease).
    func refreshPanelCertificateIfNeeded() {
        guard isRunning, let server = panelServer, !panelHosts.isEmpty else { return }
        let hosts = webCertificateHosts()
        guard Set(hosts.map { $0.lowercased() }) != Set(panelHosts.map { $0.lowercased() }) else { return }
        emit(.log("This Mac's addresses changed; renewing the web panel's certificate."))
        // Only the listener restarts: open panels on addresses that still work keep their sockets.
        server.stop(closingConnections: false)
        panelServer = nil
        panelHosts = []
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.startPanelServer() }
    }

    // MARK: Routes

    func handlePanelRequest(_ request: HTTPRequest) -> WebServer.Reply {
        if request.method == "POST" {
            // Other sites could send a "simple" cross-origin POST without asking first; a JSON content type makes the
            // browser ask (preflight), and this server never says yes.
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                return .response(api(apiError(415, "Send JSON.")))
            }
            if let origin = request.headers["origin"]?.lowercased(), !isSameOrigin(origin, request) {
                return .response(api(apiError(403, "Wrong origin.")))
            }
        }
        switch (request.method, request.path) {
        case ("GET", "/api/ping"):
            // The setup page (plain HTTP) calls this to find out whether the iPad trusts the certificate yet.
            var response = HTTPResponse.json(["ok": true])
            response.headers = ["Access-Control-Allow-Origin": "*", "Cache-Control": "no-store"]
            return .response(response)
        case ("POST", "/api/pair"):
            return .response(api(webPair(request)))
        case ("POST", "/api/claim"):
            return .response(api(webClaim(request)))
        case ("GET", "/api/session"):
            return .response(api(webSessionInfo(request)))
        case ("POST", "/api/unpair"):
            return .response(api(webUnpair(request)))
        case ("GET", "/ws"):
            return webSocketUpgrade(request)
        case ("GET", "/layout.json"), ("HEAD", "/layout.json"):
            let current = layouts.current
            var response = HTTPResponse(status: 200, body: current.data, contentType: "application/json",
                                        headers: Self.panelHeaders)
            response.headers["ETag"] = current.tag
            if request.headers["if-none-match"] == current.tag { response.status = 304 }
            return .response(response)
        case ("GET", _), ("HEAD", _):
            return .response(staticFile(request, index: "index.html", allowed: nil, headers: Self.panelHeaders))
        default:
            return .response(.text("Method not allowed", status: 405))
        }
    }

    func handleSetupRequest(_ request: HTTPRequest) -> WebServer.Reply {
        guard request.method == "GET" || request.method == "HEAD" else {
            return .response(.text("Method not allowed", status: 405))
        }
        guard let ca = certificateAuthority else { return .response(.text("Unavailable", status: 503)) }
        switch request.path {
        case "/setup.json":
            var response = HTTPResponse.json([
                "name": machine.computerName,
                "port": Int(store.config.webPort),
                "hosts": setupHosts,
                "certificate": ca.commonName,
                "fingerprint": ca.shortFingerprint,
            ])
            response.headers = ["Cache-Control": "no-store"]
            return .response(response)
        case "/PadDeck.mobileconfig":
            return .response(HTTPResponse(status: 200, body: ca.profile(machineName: machine.computerName),
                                          contentType: "application/x-apple-aspen-config",
                                          headers: ["Cache-Control": "no-store"]))
        case "/PadDeck.cer":
            return .response(HTTPResponse(status: 200, body: ca.certificate, contentType: "application/x-x509-ca-cert",
                                          headers: ["Cache-Control": "no-store"]))
        default:
            return .response(staticFile(request, index: "setup.html", allowed: Self.setupFiles, headers: Self.setupHeaders))
        }
    }

    private func staticFile(_ request: HTTPRequest, index: String, allowed: Set<String>?,
                            headers: [String: String]) -> HTTPResponse {
        var name = String(request.path.dropFirst())
        if name.isEmpty { name = index }
        if let allowed, !allowed.contains(name) { return .text("Not found", status: 404) }
        guard let file = webFiles?.file(named: name) else {
            if name == index {
                return .text("The web panel's files are missing from this build of the PadDeck agent.", status: 503)
            }
            return .text("Not found", status: 404)
        }
        var response = HTTPResponse(status: 200, body: file.data, contentType: file.contentType, headers: headers)
        response.headers["ETag"] = file.etag
        if request.headers["if-none-match"] == file.etag { response.status = 304 }
        return response
    }

    private func api(_ response: HTTPResponse) -> HTTPResponse {
        var response = response
        response.headers["Cache-Control"] = "no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        return response
    }

    private func apiError(_ status: Int, _ message: String) -> HTTPResponse {
        .json(["error": message], status: status)
    }

    private func isSameOrigin(_ origin: String, _ request: HTTPRequest) -> Bool {
        origin == "https://\((request.headers["host"] ?? "").lowercased())"
    }

    private func jsonBody(_ request: HTTPRequest) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
    }

    // MARK: Pairing

    static func makePairingCode() -> String {
        var generator = SystemRandomNumberGenerator()
        let count = UInt32(pairingCodeAlphabet.count)
        return String((0..<8).map { _ in pairingCodeAlphabet[Int(generator.next(upperBound: count))] })
    }

    /// Upper case, without dashes or spaces.
    static func normalizePairingCode(_ text: String) -> String {
        String(text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    static func formatPairingCode(_ code: String) -> String {
        "\(code.prefix(4))-\(code.dropFirst(4))"
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }

    func startWebPairing() {
        guard options.webEnabled, let ca = certificateAuthority else {
            emit(.log("The web panel isn't running, so there's nothing to pair with."))
            return
        }
        let code = Self.makePairingCode()
        let offer = WebPairingOffer(code: code, expires: Date().addingTimeInterval(PadDeck.pairingLifetime))
        webPairing = offer
        var components = URLComponents(url: setupBaseURL, resolvingAgainstBaseURL: false)
        components?.fragment = code
        emit(.webPairingOffer(WebPairing(code: Self.formatPairingCode(code), setupURL: components?.url ?? setupBaseURL,
                                         expires: offer.expires, fingerprint: ca.shortFingerprint)))
    }

    private func webPair(_ request: HTTPRequest) -> HTTPResponse {
        guard let offer = webPairing, Date() < offer.expires else {
            return apiError(403, "No pairing code is open. Make a new one on the Mac.")
        }
        guard let body = jsonBody(request), let code = body["code"] as? String else {
            return apiError(400, "The request had no pairing code.")
        }
        guard Self.constantTimeEqual(Data(Self.normalizePairingCode(code).utf8), Data(offer.code.utf8)) else {
            offer.attemptsLeft -= 1
            if offer.attemptsLeft <= 0 {
                emit(.log("Too many wrong pairing codes; the code was closed."))
                endPairing(paired: nil)
                return apiError(403, "Too many wrong codes. Make a new one on the Mac.")
            }
            return apiError(403, "That code isn't right.")
        }
        let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (body["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let device = PairedDevice(id: randomIdentifier(prefix: "web-"), key: Data.random(count: PadDeck.keyLength),
                                  name: name.isEmpty ? "iPad" : String(name.prefix(60)),
                                  model: model.isEmpty ? "Web" : String(model.prefix(40)), pairedAt: Date(), kind: .web)
        do {
            try store.update { $0.devices.append(device) }
        } catch {
            return apiError(500, "The Mac could not save the pairing: \(error.localizedDescription)")
        }
        let claim = Data.random(count: 18).base64URLEncodedString()
        webClaims[claim] = WebClaim(deviceID: device.id, expires: Date().addingTimeInterval(Self.claimLifetime))
        emit(.log("Paired with \(device.name) (web panel)."))
        endPairing(paired: device)
        emit(.devicesChanged(store.config.devices))
        return .json(["token": device.key.base64URLEncodedString(), "claim": claim, "deviceID": device.id,
                      "agentName": machine.computerName])
    }

    /// Trades a claim from the pairing tab's URL for the token, once.
    private func webClaim(_ request: HTTPRequest) -> HTTPResponse {
        guard let body = jsonBody(request), let code = body["claim"] as? String,
              let claim = webClaims.removeValue(forKey: code), Date() < claim.expires,
              let device = store.config.devices.first(where: { $0.id == claim.deviceID && $0.isWeb }) else {
            return apiError(410, "This link was already used. Pair again with a new code from the Mac.")
        }
        return .json(["token": device.key.base64URLEncodedString(), "deviceID": device.id,
                      "agentName": machine.computerName])
    }

    func webDevice(forToken token: String?) -> PairedDevice? {
        guard let token, let key = Data(base64URLEncoded: token), key.count == PadDeck.keyLength else { return nil }
        return store.config.devices.first { $0.isWeb && Self.constantTimeEqual($0.key, key) }
    }

    private func webSessionInfo(_ request: HTTPRequest) -> HTTPResponse {
        guard let device = webDevice(forToken: request.bearerToken) else {
            return apiError(401, "This iPad isn't paired with \(machine.computerName) anymore.")
        }
        return .json(["deviceID": device.id, "deviceName": device.name, "agentName": machine.computerName,
                      "agentID": store.config.agentID, "agentVersion": options.version])
    }

    private func webUnpair(_ request: HTTPRequest) -> HTTPResponse {
        guard let device = webDevice(forToken: request.bearerToken) else {
            return apiError(401, "This iPad isn't paired with \(machine.computerName) anymore.")
        }
        emit(.log("\(device.name) unpaired itself."))
        revokeNow(deviceID: device.id)
        return .json(["ok": true])
    }

    // MARK: Live connection

    private func webSocketUpgrade(_ request: HTTPRequest) -> WebServer.Reply {
        // Browsers can't set headers on a WebSocket, so the token comes in the query (inside TLS).
        guard let device = webDevice(forToken: request.query["token"]) else {
            return .response(apiError(401, "This iPad isn't paired with \(machine.computerName) anymore."))
        }
        // The panel and its socket share an origin; anything else is another site trying its luck.
        if let origin = request.headers["origin"]?.lowercased(), !isSameOrigin(origin, request) {
            return .response(apiError(403, "Wrong origin."))
        }
        return .webSocket { [weak self] socket in self?.attachWebSession(socket, device: device) }
    }

    private func attachWebSession(_ socket: WebSocket, device: PairedDevice) {
        let session = ClientSession(channel: WebClientChannel(socket: socket), kind: .web)
        session.authenticatedDeviceID = device.id
        sessions[session.id] = session
        let decoder = Wire.makeDecoder()
        socket.onText = { [weak self, weak session] text in
            guard let self, let session else { return }
            guard let message = try? decoder.decode(ClientMessage.self, from: Data(text.utf8)) else {
                self.emit(.log("Ignored a message the agent couldn't read from \(session.deviceName ?? device.name)."))
                return
            }
            self.handle(message, from: session)
        }
        socket.onClose = { [weak self, weak session] reason in
            guard let self, let session else { return }
            self.sessionClosed(session, reason: reason)
        }
        socket.start()
    }
}
