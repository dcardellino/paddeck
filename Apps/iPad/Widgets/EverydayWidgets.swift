import AudioToolbox
import CoreLocation
import EventKit
import SwiftUI

struct ClockWidget: View {
    let size: CGSize

    var body: some View {
        Card {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(context.date, formatter: Self.time)
                            .font(Theme.number(min(size.height * 0.42, size.width * 0.27), weight: .bold))
                        if size.width > 300 {
                            Text(context.date, formatter: Self.seconds)
                                .font(Theme.number(min(size.height * 0.16, 30), weight: .medium))
                                .foregroundColor(Theme.tertiary)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    Text(context.date, formatter: Self.date)
                        .font(.system(size: min(20, size.height * 0.11), weight: .semibold, design: .rounded))
                        .foregroundColor(Theme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter
    }()

    private static let seconds: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "ss"
        return formatter
    }()

    private static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter
    }()
}

/// A countdown that runs on the iPad, e.g. a 25-minute focus timer.
struct TimerWidget: View {
    let minutes: Int
    let size: CGSize
    @State private var endDate: Date?
    @State private var pausedRemaining: TimeInterval?
    @State private var finished = false

    private var total: TimeInterval { TimeInterval(minutes * 60) }

    var body: some View {
        Card {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let remaining = remaining(at: context.date)
                HStack(spacing: 18) {
                    ZStack {
                        RingGauge(value: 1 - remaining / total, color: finished ? Theme.good : Theme.ai,
                                  lineWidth: max(6, size.height * 0.05))
                        Image(systemName: finished ? "checkmark" : "timer")
                            .font(.system(size: size.height * 0.16, weight: .semibold))
                            .foregroundColor(finished ? Theme.good : Theme.ai)
                    }
                    .frame(width: size.height * 0.62, height: size.height * 0.62)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(finished ? "Done" : Format.clock(remaining))
                            .font(Theme.number(min(size.height * 0.3, 52), weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        HStack(spacing: 10) {
                            Button(endDate == nil ? (pausedRemaining == nil ? "Start" : "Resume") : "Pause") { toggle() }
                                .buttonStyle(TimerButtonStyle(color: Theme.ai))
                            if endDate != nil || pausedRemaining != nil || finished {
                                Button("Reset") { reset() }.buttonStyle(TimerButtonStyle(color: Color.white.opacity(0.14)))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: remaining <= 0) { done in
                    if done && endDate != nil { finish() }
                }
            }
        }
    }

    private func remaining(at date: Date) -> TimeInterval {
        if let endDate { return max(0, endDate.timeIntervalSince(date)) }
        if finished { return 0 }
        return pausedRemaining ?? total
    }

    private func toggle() {
        finished = false
        if let endDate {
            pausedRemaining = max(0, endDate.timeIntervalSinceNow)
            self.endDate = nil
        } else {
            endDate = Date().addingTimeInterval(pausedRemaining ?? total)
            pausedRemaining = nil
        }
    }

    private func reset() {
        endDate = nil
        pausedRemaining = nil
        finished = false
    }

    private func finish() {
        endDate = nil
        pausedRemaining = nil
        finished = true
        AudioServicesPlaySystemSound(1005)
    }
}

struct TimerButtonStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Capsule().fill(color))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

// MARK: Calendar

/// Upcoming events from the iPad's own calendars.
@MainActor
final class CalendarFeed: ObservableObject {
    enum Access { case unknown, granted, denied }

    @Published private(set) var events: [EKEvent] = []
    @Published private(set) var access: Access = .unknown
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var refreshTimer: Timer?

    func start() {
        guard access == .unknown else { return }
        let completion: @Sendable (Bool, Error?) -> Void = { [weak self] granted, _ in
            Task { @MainActor in
                guard let self else { return }
                self.access = granted ? .granted : .denied
                if granted { self.beginUpdates() }
            }
        }
        if #available(iOS 17.0, *) {
            store.requestFullAccessToEvents(completion: completion)
        } else {
            store.requestAccess(to: .event, completion: completion)
        }
    }

    private func beginUpdates() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    private func reload() {
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(36 * 3600), calendars: nil)
        events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
    }
}

struct CalendarWidget: View {
    let size: CGSize
    @StateObject private var feed = CalendarFeed()

    var body: some View {
        Card(padding: size.height < 120 ? 12 : 14) {
            Group {
                if size.height < 120 {
                    HStack(spacing: 10) {
                        Image(systemName: "calendar").foregroundColor(Theme.bad)
                        if let event = feed.events.first {
                            Text(event.startDate, formatter: Self.time).font(Theme.number(15)).foregroundColor(Theme.secondary)
                            Text(event.title ?? "Event").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        } else {
                            Text(message).font(.system(size: 14)).foregroundColor(Theme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        WidgetHeader(title: "Up next", symbol: "calendar", tint: Theme.bad)
                        if feed.events.isEmpty {
                            Spacer()
                            Text(message).font(.system(size: 15)).foregroundColor(Theme.secondary)
                            Spacer()
                        } else {
                            ForEach(feed.events.prefix(max(1, Int((size.height - 50) / 52))), id: \.eventIdentifier) { event in
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Color(cgColor: event.calendar.cgColor))
                                        .frame(width: 4, height: 38)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.title ?? "Event").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                        Text(Self.span(event)).font(.system(size: 12).monospacedDigit()).foregroundColor(Theme.secondary)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .onAppear { feed.start() }
    }

    private var message: String {
        switch feed.access {
        case .unknown: "Loading calendar…"
        case .denied: "Allow calendar access in Settings to see events."
        case .granted: "Nothing else today."
        }
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter
    }()

    private static func span(_ event: EKEvent) -> String {
        let day = Calendar.current.isDateInToday(event.startDate) ? "" : "Tomorrow, "
        return day + time.string(from: event.startDate) + " – " + time.string(from: event.endDate)
    }
}

// MARK: Weather

/// Current weather for the iPad's approximate location, from Open-Meteo (no account or key).
@MainActor
final class WeatherFeed: NSObject, ObservableObject, CLLocationManagerDelegate {
    struct Report: Equatable {
        var place: String?
        var temperature: Double
        var high: Double
        var low: Double
        var code: Int
        var isDay: Bool
    }

    @Published private(set) var report: Report?
    @Published private(set) var problem: String?
    private let manager = CLLocationManager()
    private var lastFetch = Date.distantPast
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            manager.requestLocation()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.manager.requestLocation() }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.requestLocation()
            case .denied, .restricted: self.problem = "Allow location access in Settings to see the weather."
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in await self.fetch(for: location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in if self.report == nil { self.problem = "Couldn't find your location." } }
    }

    private func fetch(for location: CLLocation) async {
        guard Date().timeIntervalSince(lastFetch) > 600 || report == nil else { return }
        lastFetch = Date()
        // Rounded to about a kilometre: enough for a forecast, and all Open-Meteo learns.
        let latitude = String(format: "%.2f", location.coordinate.latitude)
        let longitude = String(format: "%.2f", location.coordinate.longitude)
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(longitude)"
            + "&current=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=1")!
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let decoded = try JSONDecoder().decode(OpenMeteo.self, from: data)
            let place = try? await CLGeocoder().reverseGeocodeLocation(location).first?.locality
            report = Report(place: place, temperature: decoded.current.temperature_2m,
                            high: decoded.daily.temperature_2m_max.first ?? decoded.current.temperature_2m,
                            low: decoded.daily.temperature_2m_min.first ?? decoded.current.temperature_2m,
                            code: decoded.current.weather_code, isDay: decoded.current.is_day == 1)
            problem = nil
        } catch {
            if report == nil { problem = "Weather is unavailable right now." }
        }
    }

    private struct OpenMeteo: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
        }
        let current: Current
        let daily: Daily
    }
}

struct WeatherWidget: View {
    let size: CGSize
    @StateObject private var feed = WeatherFeed()

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                WidgetHeader(title: "Weather", symbol: "cloud.sun.fill", tint: Theme.download,
                             trailing: feed.report?.place)
                if let report = feed.report {
                    Spacer(minLength: 0)
                    HStack(spacing: 16) {
                        Image(systemName: Self.symbol(code: report.code, isDay: report.isDay))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: min(size.height * 0.34, 70)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Int(report.temperature.rounded()))°").font(Theme.number(min(size.height * 0.32, 64), weight: .bold))
                            Text("H \(Int(report.high.rounded()))°  L \(Int(report.low.rounded()))°")
                                .font(.system(size: 15, weight: .medium).monospacedDigit())
                                .foregroundColor(Theme.secondary)
                        }
                    }
                    Text(Self.describe(code: report.code)).font(.system(size: 15, weight: .medium)).foregroundColor(Theme.secondary)
                    Spacer(minLength: 0)
                } else {
                    Spacer()
                    Text(feed.problem ?? "Loading weather…").font(.system(size: 15)).foregroundColor(Theme.secondary)
                    Spacer()
                }
            }
        }
        .onAppear { feed.start() }
    }

    /// WMO weather interpretation codes, as Open-Meteo reports them.
    static func symbol(code: Int, isDay: Bool) -> String {
        switch code {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51...57: "cloud.drizzle.fill"
        case 61...67, 80...82: "cloud.rain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 95...99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }

    static func describe(code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1: "Mostly clear"
        case 2: "Partly cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51...57: "Drizzle"
        case 61...67: "Rain"
        case 71...77: "Snow"
        case 80...82: "Showers"
        case 85, 86: "Snow showers"
        case 95...99: "Thunderstorm"
        default: "–"
        }
    }
}
