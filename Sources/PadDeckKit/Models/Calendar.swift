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
    /// The calendar's name.
    public var calendar: String
    /// The calendar's color, e.g. `#1BADF8`.
    public var color: String?
    public var location: String?
    /// The calendar it's from, as a `CalendarID`: what a Calendar widget chooses by.
    public var calendarID: String?
    /// Other calendars with the same event, which the panel shows once: the same account on the Mac and in Google,
    /// or one meeting in two calendars.
    public var alsoIn: [String]?
    /// Only for widgets that chose one of its calendars: they're all Google calendars that aren't ticked in Google
    /// Calendar, which "All calendars" leaves out.
    public var onlyIfChosen: Bool?

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool, calendar: String, color: String?,
                location: String?, calendarID: String? = nil, alsoIn: [String]? = nil, onlyIfChosen: Bool? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendar = calendar
        self.color = color
        self.location = location
        self.calendarID = calendarID
        self.alsoIn = alsoIn
        self.onlyIfChosen = onlyIfChosen
    }
}

/// How the panel names a calendar: `mac:` and EventKit's identifier for one of this Mac's, `google:` and its ID in
/// Google Calendar for one of the connected Google account's.
public enum CalendarID {
    public static func mac(_ identifier: String) -> String { "mac:\(identifier)" }
    public static func google(_ id: String) -> String { "google:\(id)" }

    public static func isMac(_ id: String) -> Bool { id.hasPrefix("mac:") }
    public static func isGoogle(_ id: String) -> Bool { id.hasPrefix("google:") }
}

/// Which calendars the panel's Calendar widgets show, from the screens: what the agent reads.
public struct CalendarSelection: Sendable, Equatable {
    /// A widget shows every calendar: all of this Mac's, and the Google calendars ticked in Google Calendar.
    public var all: Bool
    /// The calendars widgets chose, as `CalendarID`s.
    public var chosen: Set<String>

    /// What a Calendar widget that chose nothing shows.
    public static let everything = CalendarSelection(all: true)

    public init(all: Bool = false, chosen: Set<String> = []) {
        self.all = all
        self.chosen = chosen
    }

    /// What the Calendar widgets on any of the screens' pages show.
    public init(_ layout: PanelLayout) {
        let widgets = layout.pages.flatMap(\.widgets).filter { $0.kind == "calendar" }
        self.init(all: widgets.contains { $0.calendars == nil }, chosen: Set(widgets.flatMap { $0.calendars ?? [] }))
    }
}

/// A calendar a Calendar widget can show, for choosing in the screen editor.
public struct CalendarChoice: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable {
        /// This Mac's calendars (EventKit).
        case mac
        /// The Google account connected in PadDeck.
        case google
    }

    /// A `CalendarID`.
    public var id: String
    public var name: String
    /// The calendar's color, e.g. `#1BADF8`.
    public var color: String?
    public var source: Source
    /// The account it's in: on the Mac, as Calendar names it (`iCloud`, `On My Mac`); for Google, the address.
    public var account: String
    /// Shown by "All calendars": all of this Mac's, and the Google calendars ticked in Google Calendar.
    public var inAll: Bool

    public init(id: String, name: String, color: String?, source: Source, account: String, inAll: Bool) {
        self.id = id
        self.name = name
        self.color = color
        self.source = source
        self.account = account
        self.inAll = inAll
    }
}

/// The calendars there are to choose from, and why some may be missing.
public struct CalendarChoices: Sendable, Equatable {
    /// Grouped by source and account.
    public var calendars: [CalendarChoice]
    /// Whether PadDeck may read this Mac's calendars: `unavailable` when it leaves them alone.
    public var macAccess: CalendarAccess
    /// The Google calendars: `notConnected` without a Google account, nil when PadDeck leaves Google alone.
    public var google: GoogleState?
    public var googleAccount: String?
    /// Why Google's calendars couldn't be listed, in words.
    public var googleProblem: String?

    public init(calendars: [CalendarChoice] = [], macAccess: CalendarAccess, google: GoogleState? = nil,
                googleAccount: String? = nil, googleProblem: String? = nil) {
        self.calendars = calendars
        self.macAccess = macAccess
        self.google = google
        self.googleAccount = googleAccount
        self.googleProblem = googleProblem
    }

    /// What "All calendars" shows right now, in order.
    public var shownByAll: [String] { calendars.filter(\.inAll).map(\.id) }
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
