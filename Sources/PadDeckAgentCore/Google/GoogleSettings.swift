import Foundation
import PadDeckKit

/// Where PadDeck talks to Google. Tests and the simulator UI test point all of it at a local stand-in.
public struct GoogleEndpoints: Sendable, Equatable {
    public var authorize: URL
    public var token: URL
    public var revoke: URL
    /// Gmail's API for the signed-in user, ending in `users/me/`.
    public var gmail: URL
    /// Google Calendar's API, ending in `calendar/v3/`.
    public var calendar: URL

    public init(authorize: URL, token: URL, revoke: URL, gmail: URL, calendar: URL) {
        self.authorize = authorize
        self.token = token
        self.revoke = revoke
        self.gmail = gmail
        self.calendar = calendar
    }

    public static let google = GoogleEndpoints(
        authorize: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
        token: URL(string: "https://oauth2.googleapis.com/token")!,
        revoke: URL(string: "https://oauth2.googleapis.com/revoke")!,
        gmail: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!,
        calendar: URL(string: "https://www.googleapis.com/calendar/v3/")!)

    /// Everything under one local address, for tests: `authorize`, `token`, `revoke`, `gmail/v1/users/me/…` and
    /// `calendar/v3/…`.
    public static func local(_ base: URL) -> GoogleEndpoints {
        let root = base.absoluteString.hasSuffix("/") ? base.absoluteString : base.absoluteString + "/"
        return GoogleEndpoints(authorize: URL(string: root + "authorize")!, token: URL(string: root + "token")!,
                               revoke: URL(string: root + "revoke")!, gmail: URL(string: root + "gmail/v1/users/me/")!,
                               calendar: URL(string: root + "calendar/v3/")!)
    }
}

/// What PadDeck asks Google for: nothing that could change or send anything, and no message contents.
public enum GoogleScope {
    /// Gmail's labels and headers (sender, subject, date), not the messages' contents.
    public static let gmail = "https://www.googleapis.com/auth/gmail.metadata"
    /// The list of calendars, for their names and colors.
    public static let calendarList = "https://www.googleapis.com/auth/calendar.calendarlist.readonly"
    public static let calendarEvents = "https://www.googleapis.com/auth/calendar.events.readonly"
    /// Asked for at sign-in. `openid email` tell PadDeck which account it is.
    public static let requested = ["openid", "email", gmail, calendarList, calendarEvents]
}

/// The OAuth client the user makes in Google Cloud, of type "Desktop app". Google doesn't treat a desktop client's
/// secret as a secret, but PadDeck keeps it with the sign-in, in a file only the user can read.
public struct GoogleClient: Codable, Sendable, Equatable {
    public var id: String
    public var secret: String?

    static let idSuffix = ".apps.googleusercontent.com"

    public init(id: String, secret: String?) throws {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasSuffix(Self.idSuffix), id.count > Self.idSuffix.count, !id.contains(" ") else {
            throw GoogleError.badClient("That isn't an OAuth client ID. Client IDs end in \(Self.idSuffix).")
        }
        self.id = id
        let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secret = secret?.isEmpty == false ? secret : nil
    }

    /// Reads the file Google Cloud offers with "Download JSON" when it creates the client.
    public init(downloaded data: Data) throws {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw GoogleError.badClient("That isn't the JSON file Google Cloud gives for an OAuth client.")
        }
        if object["web"] != nil {
            throw GoogleError.badClient("That client is for a web application. PadDeck needs one of type “Desktop app”.")
        }
        let fields = object["installed"] as? [String: Any] ?? object
        guard let id = fields["client_id"] as? String else {
            throw GoogleError.badClient("That isn't the JSON file Google Cloud gives for an OAuth client.")
        }
        try self.init(id: id, secret: fields["client_secret"] as? String)
    }
}

/// A signed-in Google account.
public struct GoogleAccount: Codable, Sendable, Equatable {
    /// The account's address, from Google.
    public var email: String
    public var refreshToken: String
    /// What the user allowed on Google's consent screen.
    public var scopes: [String]
    public var connected: Date
    /// Set when Google stopped accepting the sign-in, with its reason. Signing in again clears it.
    public var rejected: String?

    public init(email: String, refreshToken: String, scopes: [String], connected: Date = Date(),
                rejected: String? = nil) {
        self.email = email
        self.refreshToken = refreshToken
        self.scopes = scopes
        self.connected = connected
        self.rejected = rejected
    }

    public func allows(_ scope: String) -> Bool { scopes.contains(scope) }

    public var allowsCalendar: Bool { allows(GoogleScope.calendarList) && allows(GoogleScope.calendarEvents) }
}

/// The contents of `google.json`: the OAuth client and the signed-in account.
public struct GoogleSettings: Codable, Sendable, Equatable {
    public var client: GoogleClient?
    public var account: GoogleAccount?

    public init(client: GoogleClient? = nil, account: GoogleAccount? = nil) {
        self.client = client
        self.account = account
    }
}

/// Reads and writes `google.json` next to `agent.json`, readable only by the user. The menu-bar app and the command
/// line both change it, so the agent also looks for changes from other processes.
public final class GoogleAccountStore: @unchecked Sendable {
    public static let fileName = "google.json"

    public let url: URL
    private let lock = NSLock()
    private var _settings = GoogleSettings()
    /// The file's modification date, size and file number when it was last read.
    private var seen: [FileAttributeKey: AnyHashable]?

    public init(url: URL) {
        self.url = url
        reload()
    }

    public var settings: GoogleSettings { lock.withLock { _settings } }

    /// Changes the settings and saves them.
    @discardableResult
    public func update(_ change: (inout GoogleSettings) -> Void) throws -> GoogleSettings {
        try lock.withLock {
            var copy = _settings
            change(&copy)
            guard copy != _settings else { return copy }
            try write(copy)
            _settings = copy
            seen = stamp()
            return copy
        }
    }

    /// Reads the file again if it changed since the last look. Returns whether the settings changed.
    @discardableResult
    public func reload() -> Bool {
        lock.withLock {
            let stamp = stamp()
            if stamp == seen { return false }
            let fresh: GoogleSettings
            if stamp == nil {
                fresh = GoogleSettings()
            } else if let data = try? Data(contentsOf: url),
                      let decoded = try? JSONDecoder.store.decode(GoogleSettings.self, from: data) {
                fresh = decoded
            } else {
                // Being written, or broken: keep what's known and look again next time.
                return false
            }
            seen = stamp
            guard fresh != _settings else { return false }
            _settings = fresh
            return true
        }
    }

    private func write(_ settings: GoogleSettings) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder.store.encode(settings)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func stamp() -> [FileAttributeKey: AnyHashable]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        var stamp: [FileAttributeKey: AnyHashable] = [:]
        for key in [FileAttributeKey.modificationDate, .size, .systemFileNumber] {
            if let value = attributes[key] as? AnyHashable { stamp[key] = value }
        }
        return stamp
    }
}
