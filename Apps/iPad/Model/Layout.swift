import Foundation
import PadDeckKit

/// A widget's place on the page grid, in cells.
struct GridRect: Codable, Hashable {
    var x: Int
    var y: Int
    var w: Int
    var h: Int
}

enum WidgetKind: String, Codable, CaseIterable, Identifiable {
    case clock, timer, calendar, weather
    case cpu, memory, gpu, network, disks, system
    case nowPlaying, volume
    case button
    case sessions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clock: "Clock"
        case .timer: "Timer"
        case .calendar: "Calendar"
        case .weather: "Weather"
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .network: "Network"
        case .disks: "Disks"
        case .system: "System"
        case .nowPlaying: "Now Playing"
        case .volume: "Volume"
        case .button: "Button"
        case .sessions: "AI sessions"
        }
    }

    /// Agent data the widget needs; the iPad subscribes only to what the current page shows.
    var topics: Set<Topic> {
        switch self {
        case .cpu, .memory, .gpu, .network, .disks, .system: [.stats]
        case .nowPlaying, .volume: [.media]
        case .sessions: [.sessions]
        case .clock, .timer, .calendar, .weather, .button: []
        }
    }
}

enum DeckColor: String, Codable, CaseIterable {
    case graphite, blue, teal, green, yellow, orange, red, pink, purple
}

struct DeckButton: Codable, Hashable {
    var title: String
    /// An SF Symbol name.
    var symbol: String
    var color: DeckColor
    var action: DeckAction
}

struct WidgetConfig: Codable, Hashable {
    var button: DeckButton?
    var timerMinutes: Int?
}

struct WidgetInstance: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: WidgetKind
    /// Place on the landscape grid (12 × 8).
    var frame: GridRect
    /// Place on the portrait grid (8 × 12). Pages where a widget has none are reflowed automatically.
    var portrait: GridRect?
    var config = WidgetConfig()

    init(_ kind: WidgetKind, _ x: Int, _ y: Int, _ w: Int, _ h: Int, config: WidgetConfig = WidgetConfig()) {
        self.kind = kind
        self.frame = GridRect(x: x, y: y, w: w, h: h)
        self.config = config
    }

    static func button(_ x: Int, _ y: Int, _ title: String, _ symbol: String, _ color: DeckColor, _ action: DeckAction,
                       w: Int = 2, h: Int = 2) -> WidgetInstance {
        WidgetInstance(.button, x, y, w, h,
                       config: WidgetConfig(button: DeckButton(title: title, symbol: symbol, color: color, action: action)))
    }

    func portrait(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> WidgetInstance {
        var copy = self
        copy.portrait = GridRect(x: x, y: y, w: w, h: h)
        return copy
    }
}

struct DeckPage: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var widgets: [WidgetInstance]

    var topics: Set<Topic> { widgets.reduce(into: Set<Topic>()) { $0.formUnion($1.kind.topics) } }
}

struct PanelLayout: Codable, Hashable {
    var version = 1
    var pages: [DeckPage]

    /// The landscape grid every page is laid out on.
    static let columns = 12
    static let rows = 8
}

// MARK: Templates

extension PanelLayout {
    static var standard: PanelLayout {
        PanelLayout(pages: [home, system, deck, ai, today])
    }

    static var home: DeckPage {
        DeckPage(name: "Home", widgets: [
            WidgetInstance(.clock, 0, 0, 4, 3).portrait(0, 0, 4, 2),
            WidgetInstance(.nowPlaying, 4, 0, 5, 3).portrait(0, 2, 8, 3),
            WidgetInstance(.cpu, 9, 0, 3, 3).portrait(4, 0, 4, 2),
            WidgetInstance(.sessions, 0, 3, 5, 5).portrait(0, 5, 4, 4),
            WidgetInstance.button(5, 3, "Play/Pause", "playpause.fill", .pink, .media(command: .playPause)).portrait(4, 5, 2, 2),
            WidgetInstance.button(7, 3, "Mic", "mic.slash.fill", .red, .toggleMicMute).portrait(6, 5, 2, 2),
            WidgetInstance.button(5, 5, "Terminal", "terminal.fill", .graphite, .openApp(bundleID: "com.apple.Terminal")).portrait(4, 7, 2, 2),
            WidgetInstance.button(7, 5, "Lock", "lock.fill", .blue, .system(command: .lockScreen)).portrait(6, 7, 2, 2),
            WidgetInstance(.volume, 5, 7, 4, 1).portrait(0, 9, 8, 1),
            WidgetInstance(.memory, 9, 3, 3, 2).portrait(0, 10, 4, 2),
            WidgetInstance(.network, 9, 5, 3, 3).portrait(4, 10, 4, 2),
        ])
    }

    static var system: DeckPage {
        DeckPage(name: "System", widgets: [
            WidgetInstance(.cpu, 0, 0, 5, 4).portrait(0, 0, 8, 3),
            WidgetInstance(.memory, 5, 0, 4, 4).portrait(0, 3, 4, 3),
            WidgetInstance(.gpu, 9, 0, 3, 4).portrait(4, 3, 4, 3),
            WidgetInstance(.network, 0, 4, 5, 4).portrait(0, 6, 8, 3),
            WidgetInstance(.disks, 5, 4, 4, 4).portrait(0, 9, 4, 3),
            WidgetInstance(.system, 9, 4, 3, 4).portrait(4, 9, 4, 3),
        ])
    }

    static var deck: DeckPage {
        let buttons: [(String, String, DeckColor, DeckAction)] = [
            ("Previous", "backward.fill", .pink, .media(command: .previous)),
            ("Play/Pause", "playpause.fill", .pink, .media(command: .playPause)),
            ("Next", "forward.fill", .pink, .media(command: .next)),
            ("Quieter", "speaker.wave.1.fill", .purple, .volume(command: .down)),
            ("Louder", "speaker.wave.3.fill", .purple, .volume(command: .up)),
            ("Mute", "speaker.slash.fill", .purple, .volume(command: .toggleMute)),
            ("Mic", "mic.slash.fill", .red, .toggleMicMute),
            ("Screenshot", "camera.viewfinder", .teal, .keystroke(combo: KeyCombo(key: "4", modifiers: [.command, .shift]))),
            ("Mission Control", "rectangle.3.group", .teal, .keystroke(combo: KeyCombo(key: "up", modifiers: [.control]))),
            ("Spotlight", "magnifyingglass", .teal, .keystroke(combo: KeyCombo(key: "space", modifiers: [.command]))),
            ("Lock", "lock.fill", .blue, .system(command: .lockScreen)),
            ("Display off", "moon.fill", .blue, .system(command: .sleepDisplay)),
            ("Terminal", "terminal.fill", .graphite, .openApp(bundleID: "com.apple.Terminal")),
            ("Safari", "safari.fill", .graphite, .openApp(bundleID: "com.apple.Safari")),
            ("Finder", "folder.fill", .graphite, .openApp(bundleID: "com.apple.finder")),
            ("Music", "music.note", .graphite, .openApp(bundleID: "com.apple.Music")),
            ("Shortcuts", "square.stack.3d.up.fill", .graphite, .openApp(bundleID: "com.apple.shortcuts")),
            ("GitHub", "chevron.left.forwardslash.chevron.right", .graphite, .openURL(url: "https://github.com")),
        ]
        // Six buttons a row in landscape, four in portrait.
        var widgets = buttons.enumerated().map { index, button in
            WidgetInstance.button(2 * (index % 6), 2 * (index / 6), button.0, button.1, button.2, button.3)
                .portrait(2 * (index % 4), 2 * (index / 4), 2, 2)
        }
        widgets.append(WidgetInstance(.timer, 0, 6, 4, 2, config: WidgetConfig(timerMinutes: 25)).portrait(4, 8, 4, 2))
        widgets.append(WidgetInstance(.volume, 4, 6, 8, 2).portrait(0, 10, 8, 2))
        return DeckPage(name: "Deck", widgets: widgets)
    }

    static var ai: DeckPage {
        DeckPage(name: "AI", widgets: [
            WidgetInstance(.sessions, 0, 0, 8, 8).portrait(0, 0, 8, 7),
            WidgetInstance(.clock, 8, 0, 4, 2).portrait(0, 7, 4, 2),
            WidgetInstance(.timer, 8, 2, 4, 3, config: WidgetConfig(timerMinutes: 25)).portrait(4, 7, 4, 2),
            WidgetInstance.button(8, 5, "Terminal", "terminal.fill", .graphite, .openApp(bundleID: "com.apple.Terminal")).portrait(0, 9, 4, 2),
            WidgetInstance.button(10, 5, "Escape", "escape", .orange, .keystroke(combo: KeyCombo(key: "escape"))).portrait(4, 9, 4, 2),
            WidgetInstance(.calendar, 8, 7, 4, 1).portrait(0, 11, 8, 1),
        ])
    }

    static var today: DeckPage {
        DeckPage(name: "Today", widgets: [
            WidgetInstance(.clock, 0, 0, 6, 3).portrait(0, 0, 8, 2),
            WidgetInstance(.weather, 6, 0, 6, 3).portrait(0, 2, 8, 2),
            WidgetInstance(.calendar, 0, 3, 6, 5).portrait(0, 7, 8, 3),
            WidgetInstance(.nowPlaying, 6, 3, 6, 3).portrait(0, 4, 8, 3),
            WidgetInstance(.timer, 6, 6, 6, 2, config: WidgetConfig(timerMinutes: 25)).portrait(0, 10, 8, 2),
        ])
    }
}

/// Saves the layout as JSON in Application Support.
enum LayoutStore {
    private static var url: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("layout.json")
    }

    static func load() -> PanelLayout {
        guard let data = try? Data(contentsOf: url),
              let layout = try? JSONDecoder().decode(PanelLayout.self, from: data), !layout.pages.isEmpty else {
            return .standard
        }
        return layout
    }

    static func reset() {
        try? FileManager.default.removeItem(at: url)
    }

    static func save(_ layout: PanelLayout) {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
