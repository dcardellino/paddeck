import Foundation

/// Whether the agent may read the Mac's calendars.
public enum CalendarAccess: String, Codable, Sendable {
    case notDetermined, denied, granted
    /// EventKit isn't usable here.
    case unavailable
}

/// An event from the Mac's calendars or the connected Google account.
public struct CalendarEvent: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var calendar: String
    /// The calendar's color, e.g. `#1BADF8`.
    public var color: String?
    public var location: String?

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool, calendar: String, color: String?,
                location: String?) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendar = calendar
        self.color = color
        self.location = location
    }
}

/// The rest of today and tomorrow, from the Mac's calendars and the Google calendars of the account connected on the
/// Mac.
public struct CalendarSnapshot: Codable, Sendable, Equatable {
    /// Whether the agent may read the Mac's calendars.
    public var access: CalendarAccess
    /// From both sources, earliest first.
    public var events: [CalendarEvent]
    /// The Google calendars: `notConnected` without a Google account.
    public var google: GoogleState?
    public var googleAccount: String?
    /// When the Google calendars were last read. Nil until they have been.
    public var googleUpdated: Date?
    /// What went wrong with the Google calendars, in words.
    public var googleProblem: String?

    public init(access: CalendarAccess, events: [CalendarEvent] = [], google: GoogleState? = nil,
                googleAccount: String? = nil, googleUpdated: Date? = nil, googleProblem: String? = nil) {
        self.access = access
        self.events = events
        self.google = google
        self.googleAccount = googleAccount
        self.googleUpdated = googleUpdated
        self.googleProblem = googleProblem
    }
}
