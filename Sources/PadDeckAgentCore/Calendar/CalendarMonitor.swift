import AppKit
import EventKit
import Foundation
import PadDeckKit

/// Reads the Mac's calendars for the web panel. Access is asked for only when an iPad asks; macOS shows the prompt.
final class CalendarMonitor: @unchecked Sendable {
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    var onChange: (@Sendable () -> Void)?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store,
                                                          queue: nil) { [weak self] _ in
            self?.onChange?()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var access: CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: .notDetermined
        case .restricted, .denied: .denied
        // Same raw value as `.fullAccess` on macOS 14 and later.
        case .authorized: .granted
        // Write-only access can't read events.
        default: .denied
        }
    }

    func requestAccess(_ completion: @escaping @Sendable (Bool) -> Void) {
        if #available(macOS 14, *) {
            store.requestFullAccessToEvents { granted, _ in completion(granted) }
        } else {
            store.requestAccess(to: .event) { granted, _ in completion(granted) }
        }
    }

    /// What's left of today, and tomorrow.
    func snapshot(now: Date = Date()) -> CalendarSnapshot {
        let access = self.access
        guard access == .granted else { return CalendarSnapshot(access: access) }
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(2 * 86_400)
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .filter { $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
            .prefix(16)
            .map { event in
                CalendarEvent(id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? "Untitled",
                              start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                              calendar: event.calendar?.title ?? "", color: Self.hex(event.calendar?.cgColor),
                              location: event.location)
            }
        return CalendarSnapshot(access: .granted, events: Array(events))
    }

    private static func hex(_ color: CGColor?) -> String? {
        guard let color, let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            .map { Int(min(max(($0 * 255).rounded(), 0), 255)) }
        return String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
    }
}
