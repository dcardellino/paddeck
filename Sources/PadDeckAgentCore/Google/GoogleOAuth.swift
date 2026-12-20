import CryptoKit
import Foundation
import PadDeckKit

public enum GoogleError: Error, LocalizedError, Equatable {
    /// The OAuth client file or ID isn't usable.
    case badClient(String)
    case noClient
    case notSignedIn
    /// The sign-in in the browser didn't work out.
    case signInFailed(String)
    case cancelled
    /// Google refused the saved sign-in or the client: sign in again.
    case rejected(String)
    /// The sign-in doesn't allow this.
    case notAllowed(String)
    /// Google couldn't be reached or answered with an error; trying again later may work.
    case unavailable(String)
    /// The access token wasn't accepted (it expired or was revoked).
    case unauthorized

    public var errorDescription: String? {
        switch self {
        case .badClient(let text), .signInFailed(let text), .rejected(let text), .notAllowed(let text),
             .unavailable(let text):
            text
        case .noClient: "Choose the OAuth client from Google Cloud first."
        case .notSignedIn: "No Google account is connected."
        case .cancelled: "The sign-in was cancelled."
        case .unauthorized: "Google didn't accept PadDeck's access token."
        }
    }
}

/// The Google APIs PadDeck uses, for messages about them.
public enum GoogleAPI: String, Sendable, CaseIterable {
    case gmail, calendar

    public var name: String { self == .gmail ? "Gmail API" : "Google Calendar API" }
    /// Its page in Google Cloud's API Library, where it's turned on.
    public var libraryURL: String {
        (self == .gmail ? GoogleLinks.gmailAPI : GoogleLinks.calendarAPI).absoluteString
    }
}

/// Requests to Google, with its error answers turned into `GoogleError`s.
struct GoogleHTTP: Sendable {
    let session: URLSession

    init(session: URLSession = GoogleHTTP.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    /// An API call with the user's access token.
    func get<T: Decodable>(_ type: T.Type, _ url: URL, token: String, api: GoogleAPI) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (status, data) = try await send(request)
        switch status {
        case 200..<300:
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw GoogleError.unavailable("Google answered the \(api.name) in a way PadDeck doesn't understand.")
            }
        case 401:
            throw GoogleError.unauthorized
        default:
            throw Self.apiError(status: status, data: data, api: api)
        }
    }

    /// A form POST to the OAuth endpoints.
    func postForm(_ url: URL, _ fields: [(String, String)]) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(GoogleOAuth.formEncoded(fields).utf8)
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> (Int, Data) {
        do {
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw GoogleError.unavailable("PadDeck can't reach Google (\(error.localizedDescription)).")
        }
    }

    /// Google's JSON error answer for an API call, in words.
    static func apiError(status: Int, data: Data, api: GoogleAPI) -> GoogleError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        let message = (error?["message"] as? String) ?? ""
        let reasons = ((error?["errors"] as? [[String: Any]]) ?? []).compactMap { $0["reason"] as? String }
            + ((error?["details"] as? [[String: Any]]) ?? []).compactMap { $0["reason"] as? String }
        let text = String(decoding: data, as: UTF8.self)
        if reasons.contains("SERVICE_DISABLED") || reasons.contains("accessNotConfigured")
            || text.contains("SERVICE_DISABLED") {
            return .unavailable("The \(api.name) is turned off in your Google Cloud project. Turn it on at "
                                + "\(api.libraryURL), then wait a minute.")
        }
        if reasons.contains("insufficientPermissions") || reasons.contains("ACCESS_TOKEN_SCOPE_INSUFFICIENT") {
            return .notAllowed("PadDeck's sign-in doesn't allow reading \(api == .gmail ? "Gmail" : "your calendars"). "
                               + "Connect again and leave its box ticked.")
        }
        if status == 429 || reasons.contains("rateLimitExceeded") || reasons.contains("userRateLimitExceeded") {
            return .unavailable("Google asked PadDeck to slow down; it tries again soon.")
        }
        let detail = message.isEmpty ? "HTTP \(status)" : message
        return .unavailable("The \(api.name) answered with an error (\(detail)).")
    }
}

/// Tokens from Google's token endpoint.
struct GoogleTokens: Sendable, Equatable {
    var accessToken: String
    var expires: Date
    var refreshToken: String?
    /// What the user allowed. Missing when refreshing, which keeps what was allowed.
    var scopes: [String]?
    /// From the ID token.
    var email: String?
}

/// OAuth 2.0 for installed apps, as Google documents it: the authorization code flow with PKCE, sent back to a
/// loopback address.
enum GoogleOAuth {
    /// A PKCE verifier (43 characters) and its S256 challenge.
    static func pkce() -> (verifier: String, challenge: String) {
        let verifier = Data.random(count: 32).base64URLEncodedString()
        return (verifier, challenge(for: verifier))
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
    }

    /// The address to open in the browser.
    static func authorizationURL(endpoints: GoogleEndpoints, client: GoogleClient, redirect: String, state: String,
                                 challenge: String, scopes: [String]) -> URL {
        var components = URLComponents(url: endpoints.authorize, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = formEncoded([
            ("client_id", client.id),
            ("redirect_uri", redirect),
            ("response_type", "code"),
            ("scope", scopes.joined(separator: " ")),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
            ("state", state),
            ("access_type", "offline"),
            ("prompt", "consent"),
        ])
        return components.url!
    }

    /// Trades the code from the browser for tokens.
    static func exchange(code: String, verifier: String, redirect: String, client: GoogleClient,
                         endpoints: GoogleEndpoints, http: GoogleHTTP) async throws -> GoogleTokens {
        var fields = [("code", code), ("client_id", client.id), ("code_verifier", verifier),
                      ("grant_type", "authorization_code"), ("redirect_uri", redirect)]
        if let secret = client.secret { fields.append(("client_secret", secret)) }
        let (status, data) = try await http.postForm(endpoints.token, fields)
        return try tokens(status: status, data: data)
    }

    /// A new access token for a saved sign-in.
    static func refresh(_ refreshToken: String, client: GoogleClient, endpoints: GoogleEndpoints,
                        http: GoogleHTTP) async throws -> GoogleTokens {
        var fields = [("client_id", client.id), ("grant_type", "refresh_token"), ("refresh_token", refreshToken)]
        if let secret = client.secret { fields.append(("client_secret", secret)) }
        let (status, data) = try await http.postForm(endpoints.token, fields)
        return try tokens(status: status, data: data)
    }

    /// Ends the sign-in at Google, so the token can't be used again. Best effort.
    static func revoke(_ token: String, endpoints: GoogleEndpoints, http: GoogleHTTP) async {
        _ = try? await http.postForm(endpoints.revoke, [("token", token)])
    }

    static func tokens(status: Int, data: Data, now: Date = Date()) throws -> GoogleTokens {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let error = object["error"] as? String ?? "HTTP \(status)"
            let description = (object["error_description"] as? String)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
                .flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            switch error {
            case "invalid_grant":
                throw GoogleError.rejected("Google no longer accepts PadDeck's sign-in\(description). Sign in again.")
            case "invalid_client", "unauthorized_client", "deleted_client":
                throw GoogleError.rejected("Google doesn't accept PadDeck's OAuth client\(description). Choose the "
                                           + "client file again, then sign in.")
            default:
                if status >= 500 { throw GoogleError.unavailable("Google's sign-in service had a problem (\(error)).") }
                throw GoogleError.signInFailed("Google refused the sign-in: \(error)\(description).")
            }
        }
        guard let access = object["access_token"] as? String, !access.isEmpty else {
            throw GoogleError.unavailable("Google's answer had no access token.")
        }
        let lifetime = (object["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return GoogleTokens(accessToken: access, expires: now.addingTimeInterval(lifetime),
                            refreshToken: object["refresh_token"] as? String,
                            scopes: (object["scope"] as? String).map { $0.split(separator: " ").map(String.init) },
                            email: (object["id_token"] as? String).flatMap(email(fromIDToken:)))
    }

    /// The `email` claim of an ID token. It comes straight from Google's token endpoint over HTTPS, so its
    /// signature needn't be checked here (Google documents this).
    static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2, let payload = Data(base64URLEncoded: String(parts[1])),
              let claims = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return nil }
        return claims["email"] as? String
    }

    /// `application/x-www-form-urlencoded`, with everything but unreserved characters escaped.
    static func formEncoded(_ fields: [(String, String)]) -> String {
        fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// An API address: `base` plus `path` (already escaped) and the query.
    static func url(_ base: URL, _ path: String, query: [(String, String)] = []) -> URL {
        let root = base.absoluteString.hasSuffix("/") ? base.absoluteString : base.absoluteString + "/"
        var components = URLComponents(string: root + path)!
        if !query.isEmpty { components.percentEncodedQuery = formEncoded(query) }
        return components.url!
    }
}
