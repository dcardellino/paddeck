import Foundation

/// How reading one Google service (Gmail or Google Calendar) is going on the Mac.
public enum GoogleState: String, Codable, Sendable {
    /// No Google account is connected on the Mac.
    case notConnected
    case ok
    /// Google no longer accepts the saved sign-in: it was removed in the Google account, it expired, or the password
    /// changed. Sign in again on the Mac.
    case signInAgain
    /// The sign-in didn't allow this service: it was unticked on Google's consent screen.
    case notAllowed
    /// The last attempt failed, for example without internet, or the API is turned off in the Google Cloud
    /// project. What's shown is from before.
    case unavailable
}

/// Google Cloud's pages for setting up PadDeck's access.
public enum GoogleLinks {
    /// Google Cloud's Personal mode, for an app only its creator signs in to: where to create PadDeck's OAuth client.
    public static let personalSetup = URL(string: "https://console.cloud.google.com/auth/overview/personal")!
    /// The OAuth clients of the selected project, for the other ways to set up.
    public static let clients = URL(string: "https://console.cloud.google.com/auth/clients")!
    /// Where the Gmail API is turned on.
    public static let gmailAPI = URL(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!
    /// Where the Google Calendar API is turned on.
    public static let calendarAPI =
        URL(string: "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com")!
}

/// An unread conversation in the inbox, shown by its newest unread message.
public struct MailMessage: Codable, Sendable, Equatable, Identifiable {
    /// The message's ID in Gmail.
    public var id: String
    /// The conversation's ID in Gmail.
    public var thread: String
    /// The sender's name, or their address when the message gives no name.
    public var from: String
    public var subject: String
    public var date: Date
    /// Opens the conversation in Gmail, on the Mac.
    public var url: String

    public init(id: String, thread: String, from: String, subject: String, date: Date, url: String) {
        self.id = id
        self.thread = thread
        self.from = from
        self.subject = subject
        self.date = date
        self.url = url
    }
}

/// Gmail's inbox, read on the Mac. PadDeck reads senders, subjects and dates, never message contents.
public struct MailSnapshot: Codable, Sendable, Equatable {
    public var state: GoogleState
    /// The Google account, e.g. `name@gmail.com`.
    public var account: String?
    /// Unread conversations in the inbox, as Gmail counts them. Nil until Gmail has been read.
    public var unread: Int?
    /// The newest unread conversations, newest first.
    public var messages: [MailMessage]
    /// When Gmail was last read.
    public var updated: Date?
    /// What went wrong, in words, when `state` isn't `ok`.
    public var problem: String?

    public init(state: GoogleState, account: String? = nil, unread: Int? = nil, messages: [MailMessage] = [],
                updated: Date? = nil, problem: String? = nil) {
        self.state = state
        self.account = account
        self.unread = unread
        self.messages = messages
        self.updated = updated
        self.problem = problem
    }
}
