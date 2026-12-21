import Foundation
import PadDeckKit

/// Reads the events of the Google calendars the screens show, for the same window as the Mac's calendars: what's left
/// of today, and tomorrow. "All calendars" means the ones the user ticks in Google Calendar.
struct GoogleCalendarReader: Sendable {
    let http: GoogleHTTP
    let endpoints: GoogleEndpoints

    /// The calendar list, and the events of the calendars `selection` shows.
    func read(token: String, from start: Date, to end: Date, selection: CalendarSelection = .everything,
              calendar: Calendar = .current) async throws -> (calendars: [Entry], events: [CalendarEvent]) {
        let calendars = try await list(token: token)
        let shown = calendars.filter { selection.reads($0) }
        let http = self.http
        let endpoints = self.endpoints
        let query = [("timeMin", Self.timestamp(start)), ("timeMax", Self.timestamp(end)), ("singleEvents", "true"),
                     ("orderBy", "startTime"), ("maxResults", "50")]
        let events = try await withThrowingTaskGroup(of: [CalendarEvent].self) { group in
            for entry in shown {
                group.addTask {
                    let url = GoogleOAuth.url(endpoints.calendar, "calendars/\(GoogleOAuth.escape(entry.id))/events",
                                              query: query)
                    do {
                        let page = try await http.get(EventList.self, url, token: token, api: .calendar)
                        return (page.items ?? []).compactMap { Self.event($0, in: entry, calendar: calendar) }
                    } catch GoogleError.unavailable {
                        // One calendar that can't be read (unsubscribed meanwhile, say) leaves out only itself.
                        return []
                    }
                }
            }
            var all: [CalendarEvent] = []
            for try await events in group { all += events }
            return all
        }
        return (calendars, events.filter { $0.end > start }.sorted { ($0.start, $0.title) < ($1.start, $1.title) })
    }

    /// The calendars in the user's list in Google Calendar.
    func list(token: String) async throws -> [Entry] {
        let url = GoogleOAuth.url(endpoints.calendar, "users/me/calendarList",
                                  query: [("minAccessRole", "reader"), ("maxResults", "250")])
        return try await http.get(CalendarList.self, url, token: token, api: .calendar).items ?? []
    }

    /// The listed calendars as the screen editor offers them: the primary one first, then by name.
    static func choices(_ calendars: [Entry], account: String) -> [CalendarChoice] {
        func title(_ entry: Entry) -> String { entry.name.isEmpty ? entry.id : entry.name }
        return calendars.filter(\.isListed)
            .sorted { first, second in
                if (first.primary ?? false) != (second.primary ?? false) { return first.primary ?? false }
                return title(first).localizedStandardCompare(title(second)) == .orderedAscending
            }
            .map { entry in
                CalendarChoice(id: CalendarID.google(entry.id), name: title(entry), color: color(entry.backgroundColor),
                               source: .google, account: account, inAll: entry.isShown)
            }
    }

    // MARK: Google's answers

    struct CalendarList: Decodable {
        var items: [Entry]?
    }

    struct Entry: Decodable, Sendable {
        var id: String
        var summary: String?
        var summaryOverride: String?
        var backgroundColor: String?
        var selected: Bool?
        var hidden: Bool?
        var primary: Bool?
        var deleted: Bool?

        /// In Google Calendar's list of calendars: not hidden from it, not deleted.
        var isListed: Bool { !(hidden ?? false) && !(deleted ?? false) }

        /// Listed and ticked in Google Calendar (the primary calendar counts as ticked): what "All calendars" shows.
        var isShown: Bool { isListed && ((selected ?? false) || (primary ?? false)) }

        var name: String { summaryOverride ?? summary ?? "" }
    }

    struct EventList: Decodable {
        var items: [Event]?
    }

    struct Event: Decodable {
        struct Moment: Decodable {
            /// All-day events: `2026-12-20`.
            var date: String?
            /// Others, with an offset: `2026-12-20T09:30:00+01:00`.
            var dateTime: String?
        }

        struct Attendee: Decodable {
            var isSelf: Bool?
            var responseStatus: String?

            enum CodingKeys: String, CodingKey {
                case isSelf = "self"
                case responseStatus
            }
        }

        var id: String
        var status: String?
        var summary: String?
        var location: String?
        var eventType: String?
        var start: Moment?
        var end: Moment?
        var attendees: [Attendee]?
    }

    // MARK: Parsing

    static func event(_ event: Event, in entry: Entry, calendar: Calendar) -> CalendarEvent? {
        // Working locations ("Home", "Office") are markers, not events.
        guard event.status != "cancelled", event.eventType != "workingLocation" else { return nil }
        if event.attendees?.contains(where: { $0.isSelf == true && $0.responseStatus == "declined" }) == true {
            return nil
        }
        guard let startMoment = event.start, let endMoment = event.end,
              let start = date(startMoment, calendar: calendar), let end = date(endMoment, calendar: calendar) else {
            return nil
        }
        let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CalendarEvent(id: "google:\(entry.id):\(event.id)", title: event.summary ?? "", start: start,
                             end: max(start, end), isAllDay: startMoment.date != nil, calendar: entry.name,
                             color: color(entry.backgroundColor), location: location?.isEmpty == false ? location : nil,
                             calendarID: CalendarID.google(entry.id), onlyIfChosen: entry.isShown ? nil : true)
    }

    static func date(_ moment: Event.Moment, calendar: Calendar) -> Date? {
        if let text = moment.dateTime { return parseTimestamp(text) }
        guard let text = moment.date else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        // An all-day event starts at midnight here, as in Google Calendar.
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func parseTimestamp(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// `#a4bdfc` as `#A4BDFC`; anything else as nil.
    static func color(_ text: String?) -> String? {
        guard let text, text.count == 7, text.hasPrefix("#"),
              text.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return text.uppercased()
    }
}

extension CalendarSelection {
    /// Whether the screens show this Google calendar: one widget shows all calendars and it's ticked in Google
    /// Calendar, or a widget chose it.
    func reads(_ entry: GoogleCalendarReader.Entry) -> Bool {
        entry.isListed && ((all && entry.isShown) || chosen.contains(CalendarID.google(entry.id)))
    }
}
