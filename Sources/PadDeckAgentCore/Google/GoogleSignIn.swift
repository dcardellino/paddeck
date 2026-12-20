import Foundation
import PadDeckKit

/// One sign-in in the browser. PadDeck listens on 127.0.0.1, on a port the system picks, for Google to send the
/// browser back with a code, which it trades for tokens. PKCE and a random `state` make the code useless to anyone
/// else, and the listener closes as soon as the sign-in ends.
final class GoogleSignIn: @unchecked Sendable {
    private struct Callback: Sendable {
        let code: String
        let respond: @Sendable (HTTPResponse) -> Void
    }

    private let client: GoogleClient
    private let endpoints: GoogleEndpoints
    private let http: GoogleHTTP
    private let scopes: [String]
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "dev.paddeck.google-sign-in")
    private let lock = NSLock()
    private var server: LocalHTTPServer?
    private var waiter: CheckedContinuation<Callback, Error>?
    private var outcome: Result<Callback, Error>?
    private var finished = false

    init(client: GoogleClient, endpoints: GoogleEndpoints, http: GoogleHTTP, scopes: [String] = GoogleScope.requested,
         timeout: TimeInterval = 300) {
        self.client = client
        self.endpoints = endpoints
        self.http = http
        self.scopes = scopes
        self.timeout = timeout
    }

    /// Opens Google's sign-in with `open`, waits for the browser to come back and returns the tokens.
    func run(open: @Sendable (URL) -> Void) async throws -> GoogleTokens {
        let (verifier, challenge) = GoogleOAuth.pkce()
        let state = Data.random(count: 16).base64URLEncodedString()
        defer { stopListening() }
        let port = try await listen(state: state)
        let redirect = "http://127.0.0.1:\(port)"
        open(GoogleOAuth.authorizationURL(endpoints: endpoints, client: client, redirect: redirect, state: state,
                                          challenge: challenge, scopes: scopes))
        let timer = DispatchWorkItem { [weak self] in
            self?.finish(.failure(GoogleError.signInFailed("The sign-in took too long. Start it again.")))
        }
        queue.asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }

        let callback = try await waitForCallback()
        do {
            let tokens = try await GoogleOAuth.exchange(code: callback.code, verifier: verifier, redirect: redirect,
                                                        client: client, endpoints: endpoints, http: http)
            callback.respond(.html(Self.page(title: "PadDeck is connected to Google",
                                             text: "You can close this tab and go back to PadDeck.")))
            return tokens
        } catch {
            callback.respond(.html(Self.page(title: "PadDeck couldn’t connect", text: error.localizedDescription)))
            throw error
        }
    }

    func cancel() {
        finish(.failure(GoogleError.cancelled))
    }

    private func listen(state: String) async throws -> UInt16 {
        let server = LocalHTTPServer(port: 0, queue: queue) { [weak self] request, respond in
            guard let self else { return respond(.text("Gone", status: 410)) }
            self.handle(request, state: state, respond: respond)
        }
        lock.withLock { self.server = server }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            server.onListening = { [weak server] error in
                guard once.claim() else { return }
                if let port = server?.listeningPort, error == nil {
                    continuation.resume(returning: port)
                } else {
                    let reason = error.map { " (\($0.localizedDescription))" } ?? ""
                    continuation.resume(throwing: GoogleError.signInFailed(
                        "PadDeck couldn’t listen for Google’s answer\(reason)."))
                }
            }
            do {
                try server.start()
            } catch {
                if once.claim() {
                    continuation.resume(throwing: GoogleError.signInFailed(
                        "PadDeck couldn’t listen for Google’s answer (\(error.localizedDescription))."))
                }
            }
        }
    }

    private func stopListening() {
        lock.withLock { server }?.stop()
    }

    private func handle(_ request: HTTPRequest, state: String, respond: @escaping @Sendable (HTTPResponse) -> Void) {
        guard request.method == "GET", request.path == "/" else { return respond(.text("Not found", status: 404)) }
        guard request.query["state"] == state else {
            return respond(.html(Self.page(title: "This sign-in is out of date", text: "Start it again from PadDeck."),
                                 status: 400))
        }
        if lock.withLock({ finished }) {
            return respond(.html(Self.page(title: "PadDeck already has Google’s answer", text: "You can close this tab.")))
        }
        if let error = request.query["error"] {
            let text = error == "access_denied" ? "PadDeck wasn’t allowed to read your Google account."
                : "Google stopped the sign-in (\(error))."
            respond(.html(Self.page(title: "PadDeck isn’t connected", text: text)))
            finish(.failure(GoogleError.signInFailed(text)))
            return
        }
        guard let code = request.query["code"], !code.isEmpty else { return respond(.text("Bad request", status: 400)) }
        finish(.success(Callback(code: code, respond: respond)))
    }

    private func finish(_ result: Result<Callback, Error>) {
        let waiting: CheckedContinuation<Callback, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            if let waiter {
                self.waiter = nil
                return waiter
            }
            outcome = result
            return nil
        }
        waiting?.resume(with: result)
    }

    private func waitForCallback() async throws -> Callback {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Callback, Error>) in
                let ready: Result<Callback, Error>? = lock.withLock {
                    if let outcome { return outcome }
                    waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(GoogleError.cancelled))
        }
    }

    /// The page the browser shows when it comes back. The text never contains markup; it's escaped anyway.
    static func page(title: String, text: String) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>\(escape(title))</title><style>
        body{font:17px/1.45 -apple-system,system-ui,sans-serif;margin:0;display:grid;place-items:center;min-height:100vh;
        background:#0a0b0f;color:#fff}main{max-width:30em;padding:2em;text-align:center}p{color:rgba(255,255,255,.65)}
        </style></head><body><main><h1>\(escape(title))</h1><p>\(escape(text))</p></main></body></html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// True for the first caller only.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
