import Foundation

// The web panel's screens, as in the agent's `layout.json`: pages of widgets on a grid that is 12 × 8 cells in
// landscape and 8 × 12 in portrait. Every widget has a spot in each orientation.

/// Columns and rows of the panel's grid.
public struct GridSize: Sendable, Hashable {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

public enum PanelOrientation: String, Sendable, CaseIterable, Identifiable {
    case landscape, portrait

    public var id: String { rawValue }

    /// The grid the panel's CSS lays out in this orientation.
    public var grid: GridSize {
        self == .landscape ? GridSize(columns: 12, rows: 8) : GridSize(columns: 8, rows: 12)
    }
}

/// A widget's spot: the column and row of its top left cell, counted from 0, and its size in cells. Saved as
/// `[x, y, width, height]`.
public struct GridRect: Codable, Sendable, Hashable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }

    public func intersects(_ other: GridRect) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }

    public func fits(in grid: GridSize) -> Bool {
        x >= 0 && y >= 0 && width >= 1 && height >= 1 && maxX <= grid.columns && maxY <= grid.rows
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        x = try container.decode(Int.self)
        y = try container.decode(Int.self)
        width = try container.decode(Int.self)
        height = try container.decode(Int.self)
        guard container.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "A spot has four numbers.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
        try container.encode(width)
        try container.encode(height)
    }
}

/// A deck button: what it shows and what it does on the Mac.
public struct PanelButton: Codable, Sendable, Equatable {
    public var title: String
    /// One of `PanelButton.icons`, which the panel's icons.js can draw.
    public var icon: String
    /// One of `PanelButton.colors`.
    public var color: String
    public var action: DeckAction

    public init(title: String, icon: String, color: String, action: DeckAction) {
        self.title = title
        self.icon = icon
        self.color = color
        self.action = action
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "square.fill"
        color = try container.decodeIfPresent(String.self, forKey: .color) ?? "graphite"
        action = try container.decode(DeckAction.self, forKey: .action)
    }

    /// What a new button starts as.
    public static let new = PanelButton(title: "Terminal", icon: "terminal.fill", color: "graphite",
                                        action: .openApp(bundleID: "com.apple.Terminal"))

    /// The icons the panel draws (icons.js), in its order.
    public static let icons = [
        "play.fill", "pause.fill", "playpause.fill", "backward.fill", "forward.fill", "speaker.fill",
        "speaker.wave.1.fill", "speaker.wave.2.fill", "speaker.wave.3.fill", "speaker.slash.fill", "mic.fill",
        "mic.slash.fill", "terminal.fill", "lock.fill", "camera.viewfinder", "rectangle.3.group", "magnifyingglass",
        "moon.fill", "safari.fill", "folder.fill", "music.note", "square.stack.3d.up.fill",
        "chevron.left.forwardslash.chevron.right", "escape", "slider.horizontal.3", "gauge.with.needle", "sparkles",
        "xmark", "checkmark", "calendar", "envelope", "envelope.fill", "timer", "clock", "cpu", "memorychip", "gpu", "arrow.down", "arrow.up",
        "network", "internaldrive", "desktopcomputer", "battery", "thermometer", "wifi.slash", "arrow.clockwise",
        "plus", "minus", "link", "exclamationmark.triangle", "rectangle.portrait.and.arrow.right",
        "square.and.arrow.up", "plus.app", "checkmark.shield", "sun.max.fill", "moon.stars.fill", "cloud.fill",
        "cloud.sun.fill", "cloud.moon.fill", "cloud.rain.fill", "cloud.heavyrain.fill", "cloud.snow.fill",
        "cloud.bolt.fill", "cloud.fog.fill", "square.fill",
    ]

    /// The panel's button colors (DECK_COLORS in widgets.js), as RGB hex.
    public static let colors: [(name: String, hex: String)] = [
        ("graphite", "#3A3F4B"), ("blue", "#3B82F6"), ("teal", "#14B8A6"), ("green", "#22C55E"),
        ("yellow", "#EAB308"), ("orange", "#F97316"), ("red", "#EF4444"), ("pink", "#EC4899"), ("purple", "#8B5CF6"),
    ]
}

/// What the editor knows about each kind of widget the panel has.
public struct PanelWidgetKind: Sendable, Identifiable {
    public let kind: String
    public let name: String
    /// An SF Symbol for the editor.
    public let symbol: String
    public let group: String
    public let landscape: GridSize
    public let portrait: GridSize
    /// The smallest size it still reads well at.
    public let minimum: GridSize

    public var id: String { kind }

    public func usualSize(in orientation: PanelOrientation) -> GridSize {
        orientation == .landscape ? landscape : portrait
    }

    /// Every kind the panel can show (the FACTORIES table in widgets.js), in the editor's order.
    public static let all: [PanelWidgetKind] = [
        kind("clock", "Clock", "clock", "Today", 4, 3, 4, 2, min: 2, 1),
        kind("timer", "Timer", "timer", "Today", 4, 2, 4, 2, min: 3, 2),
        kind("calendar", "Calendar", "calendar", "Today", 6, 5, 8, 3, min: 3, 3),
        kind("mail", "Mail", "envelope", "Today", 4, 4, 8, 3, min: 3, 2),
        kind("weather", "Weather", "cloud.sun", "Today", 6, 3, 8, 2, min: 3, 2),
        kind("cpu", "CPU", "cpu", "Mac", 3, 3, 4, 2, min: 2, 2),
        kind("memory", "Memory", "memorychip", "Mac", 3, 2, 4, 2, min: 2, 2),
        kind("gpu", "GPU", "cube", "Mac", 3, 4, 4, 3, min: 2, 2),
        kind("network", "Network", "network", "Mac", 3, 3, 4, 2, min: 2, 2),
        kind("disks", "Disks", "internaldrive", "Mac", 4, 4, 4, 3, min: 2, 2),
        kind("system", "This Mac", "desktopcomputer", "Mac", 3, 4, 4, 3, min: 2, 2),
        kind("nowPlaying", "Now Playing", "music.note", "Media", 5, 3, 8, 3, min: 3, 2),
        kind("volume", "Volume", "speaker.wave.2.fill", "Media", 4, 1, 8, 1, min: 2, 1),
        kind("sessions", "AI Sessions", "sparkles", "AI", 5, 5, 8, 4, min: 3, 3),
        kind("aiUsage", "AI Usage", "gauge.with.needle", "AI", 4, 4, 8, 3, min: 3, 3),
        kind("button", "Button", "button.programmable", "Deck", 2, 2, 2, 2, min: 1, 1),
    ]

    public static func named(_ kind: String) -> PanelWidgetKind? { all.first { $0.kind == kind } }

    private static func kind(_ kind: String, _ name: String, _ symbol: String, _ group: String, _ width: Int,
                             _ height: Int, _ portraitWidth: Int, _ portraitHeight: Int, min minWidth: Int,
                             _ minHeight: Int) -> PanelWidgetKind {
        PanelWidgetKind(kind: kind, name: name, symbol: symbol, group: group,
                        landscape: GridSize(columns: width, rows: height),
                        portrait: GridSize(columns: portraitWidth, rows: portraitHeight),
                        minimum: GridSize(columns: minWidth, rows: minHeight))
    }
}

/// One widget on a page. The `id` only tells widgets apart while editing; it isn't saved.
public struct PanelWidget: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var kind: String
    /// The spot in landscape.
    public var frame: GridRect
    public var portrait: GridRect
    public var button: PanelButton?
    public var timerMinutes: Int?
    /// The calendars a Calendar widget shows, as `CalendarID`s. Nil shows them all.
    public var calendars: [String]?

    public init(kind: String, frame: GridRect, portrait: GridRect, button: PanelButton? = nil,
                timerMinutes: Int? = nil, calendars: [String]? = nil) {
        self.kind = kind
        self.frame = frame
        self.portrait = portrait
        self.button = button
        self.timerMinutes = timerMinutes
        self.calendars = calendars
    }

    enum CodingKeys: String, CodingKey { case kind, frame, portrait, button, timerMinutes, calendars }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(String.self, forKey: .kind)
        frame = try container.decode(GridRect.self, forKey: .frame)
        // The panel uses the landscape spot when there's no portrait one.
        portrait = try container.decodeIfPresent(GridRect.self, forKey: .portrait) ?? frame
        button = try container.decodeIfPresent(PanelButton.self, forKey: .button)
        timerMinutes = try container.decodeIfPresent(Int.self, forKey: .timerMinutes)
        calendars = try container.decodeIfPresent([String].self, forKey: .calendars)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(frame, forKey: .frame)
        try container.encode(portrait, forKey: .portrait)
        try container.encodeIfPresent(timerMinutes, forKey: .timerMinutes)
        try container.encodeIfPresent(calendars, forKey: .calendars)
        try container.encodeIfPresent(button, forKey: .button)
    }

    public static func == (lhs: PanelWidget, rhs: PanelWidget) -> Bool {
        lhs.kind == rhs.kind && lhs.frame == rhs.frame && lhs.portrait == rhs.portrait && lhs.button == rhs.button
            && lhs.timerMinutes == rhs.timerMinutes && lhs.calendars == rhs.calendars
    }

    public func rect(in orientation: PanelOrientation) -> GridRect {
        orientation == .landscape ? frame : portrait
    }

    public mutating func setRect(_ rect: GridRect, in orientation: PanelOrientation) {
        if orientation == .landscape { frame = rect } else { portrait = rect }
    }

    public var info: PanelWidgetKind? { PanelWidgetKind.named(kind) }

    /// How the editor names it: a button by its title.
    public var displayName: String {
        if kind == "button", let title = button?.title, !title.isEmpty { return title }
        return info?.name ?? kind
    }
}

/// One page of the panel, with its tab name. The `id` isn't saved.
public struct PanelPage: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var name: String
    public var widgets: [PanelWidget]

    public init(name: String, widgets: [PanelWidget] = []) {
        self.name = name
        self.widgets = widgets
    }

    enum CodingKeys: String, CodingKey { case name, widgets }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        widgets = try container.decodeIfPresent([PanelWidget].self, forKey: .widgets) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(widgets, forKey: .widgets)
    }

    public static func == (lhs: PanelPage, rhs: PanelPage) -> Bool {
        lhs.name == rhs.name && lhs.widgets == rhs.widgets
    }

    /// Whether `rect` is inside the grid and clear of every other widget.
    public func isFree(_ rect: GridRect, in orientation: PanelOrientation, ignoring id: UUID? = nil) -> Bool {
        rect.fits(in: orientation.grid)
            && !widgets.contains { $0.id != id && $0.rect(in: orientation).intersects(rect) }
    }

    /// The first free spot of this size, row by row from the top left.
    public func freeSpot(width: Int, height: Int, in orientation: PanelOrientation) -> GridRect? {
        let grid = orientation.grid
        guard width >= 1, height >= 1, width <= grid.columns, height <= grid.rows else { return nil }
        for y in 0...(grid.rows - height) {
            for x in 0...(grid.columns - width) {
                let rect = GridRect(x: x, y: y, width: width, height: height)
                if isFree(rect, in: orientation) { return rect }
            }
        }
        return nil
    }

    /// A spot for a new widget: its usual size if there's room, otherwise the largest smaller size that fits.
    public func placement(usual: GridSize, minimum: GridSize, in orientation: PanelOrientation) -> GridRect? {
        var sizes: [GridSize] = []
        for width in stride(from: usual.columns, through: max(1, minimum.columns), by: -1) {
            for height in stride(from: usual.rows, through: max(1, minimum.rows), by: -1) {
                sizes.append(GridSize(columns: width, rows: height))
            }
        }
        sizes.sort { ($0.columns * $0.rows, $0.columns) > ($1.columns * $1.rows, $1.columns) }
        for size in sizes {
            if let spot = freeSpot(width: size.columns, height: size.rows, in: orientation) { return spot }
        }
        return nil
    }
}

/// The panel's pages. Decode it from `layout.json`; `fileData()` writes it back.
public struct PanelLayout: Codable, Sendable, Equatable {
    public static let version = 1
    /// More tabs than this don't fit the panel's top bar on smaller iPads.
    public static let maximumPages = 8

    public var pages: [PanelPage]

    public init(pages: [PanelPage]) {
        self.pages = pages
    }

    enum CodingKeys: String, CodingKey { case version, columns, rows, pages }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let version = try container.decodeIfPresent(Int.self, forKey: .version), version > Self.version {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container,
                                                   debugDescription: "Made by a newer version of PadDeck.")
        }
        pages = try container.decode([PanelPage].self, forKey: .pages)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(PanelOrientation.landscape.grid.columns, forKey: .columns)
        try container.encode(PanelOrientation.landscape.grid.rows, forKey: .rows)
        try container.encode(pages, forKey: .pages)
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(PanelLayout.self, from: data)
    }

    // MARK: Checks

    /// What would look wrong on the panel: no pages, nameless pages, widgets outside a grid or on top of each other.
    public func problems() -> [String] {
        var problems: [String] = []
        if pages.isEmpty { problems.append("There are no pages.") }
        for (number, page) in pages.enumerated() {
            let title = page.name.isEmpty ? "Page \(number + 1)" : "“\(page.name)”"
            if page.name.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("\(title) has no name.") }
            for orientation in PanelOrientation.allCases {
                for (index, widget) in page.widgets.enumerated() {
                    let rect = widget.rect(in: orientation)
                    if !rect.fits(in: orientation.grid) {
                        problems.append("\(title): \(widget.displayName) doesn't fit the \(orientation.rawValue) grid.")
                        continue
                    }
                    for other in page.widgets[(index + 1)...] where other.rect(in: orientation).intersects(rect) {
                        problems.append("\(title): \(widget.displayName) and \(other.displayName) overlap in "
                            + "\(orientation.rawValue).")
                    }
                }
            }
        }
        return problems
    }

    // MARK: Editing

    public func pageIndex(_ id: UUID) -> Int? { pages.firstIndex { $0.id == id } }

    /// Adds a widget where there's room in both orientations, at its usual size or the largest smaller one that fits.
    /// Returns its id, or nil when the page has no room for it.
    @discardableResult
    public mutating func addWidget(_ kind: String, toPage pageID: UUID, button: PanelButton? = nil) -> UUID? {
        guard let index = pageIndex(pageID) else { return nil }
        let info = PanelWidgetKind.named(kind)
        let minimum = info?.minimum ?? GridSize(columns: 1, rows: 1)
        let page = pages[index]
        guard let frame = page.placement(usual: info?.landscape ?? minimum, minimum: minimum, in: .landscape),
              let portrait = page.placement(usual: info?.portrait ?? minimum, minimum: minimum, in: .portrait)
        else { return nil }
        var widget = PanelWidget(kind: kind, frame: frame, portrait: portrait)
        if kind == "button" { widget.button = button ?? .new }
        if kind == "timer" { widget.timerMinutes = 25 }
        pages[index].widgets.append(widget)
        return widget.id
    }

    /// Puts a copy of a widget on a page (its own or another), at the same size if there's room.
    @discardableResult
    public mutating func copyWidget(_ id: UUID, toPage pageID: UUID) -> UUID? {
        guard let widget = pages.lazy.flatMap(\.widgets).first(where: { $0.id == id }),
              let index = pageIndex(pageID) else { return nil }
        let minimum = widget.info?.minimum ?? GridSize(columns: 1, rows: 1)
        let page = pages[index]
        let usual = { (orientation: PanelOrientation) in
            GridSize(columns: widget.rect(in: orientation).width, rows: widget.rect(in: orientation).height)
        }
        guard let frame = page.placement(usual: usual(.landscape), minimum: minimum, in: .landscape),
              let portrait = page.placement(usual: usual(.portrait), minimum: minimum, in: .portrait) else { return nil }
        var copy = widget
        copy.id = UUID()
        copy.frame = frame
        copy.portrait = portrait
        pages[index].widgets.append(copy)
        return copy.id
    }

    /// Moves a widget to another page, where there's room. Returns false when there isn't.
    @discardableResult
    public mutating func moveWidget(_ id: UUID, toPage pageID: UUID) -> Bool {
        guard let from = pages.firstIndex(where: { $0.widgets.contains { $0.id == id } }) else { return false }
        if pages[from].id == pageID { return true }
        guard let copy = copyWidget(id, toPage: pageID), let to = pageIndex(pageID),
              let widgetIndex = pages[to].widgets.firstIndex(where: { $0.id == copy }) else { return false }
        pages[to].widgets[widgetIndex].id = id
        pages[from].widgets.removeAll { $0.id == id }
        return true
    }

    public mutating func removeWidget(_ id: UUID) {
        for index in pages.indices { pages[index].widgets.removeAll { $0.id == id } }
    }

    /// Adds an empty page after the others. Returns nil when there are already as many pages as fit.
    @discardableResult
    public mutating func addPage(named name: String = "Page") -> UUID? {
        guard pages.count < Self.maximumPages else { return nil }
        let page = PanelPage(name: uniquePageName(name))
        pages.append(page)
        return page.id
    }

    /// Adds a copy of a page right after it.
    @discardableResult
    public mutating func duplicatePage(_ id: UUID) -> UUID? {
        guard pages.count < Self.maximumPages, let index = pageIndex(id) else { return nil }
        var copy = pages[index]
        copy.id = UUID()
        copy.name = uniquePageName(copy.name)
        for widget in copy.widgets.indices { copy.widgets[widget].id = UUID() }
        pages.insert(copy, at: index + 1)
        return copy.id
    }

    /// Removes a page, but never the last one.
    @discardableResult
    public mutating func removePage(_ id: UUID) -> Bool {
        guard pages.count > 1, let index = pageIndex(id) else { return false }
        pages.remove(at: index)
        return true
    }

    /// `name`, or `name 2`, `name 3`… when a page already has it.
    public func uniquePageName(_ name: String) -> String {
        let base = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Page" : name
        let taken = Set(pages.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    // MARK: File

    /// The layout as PadDeck saves it: one widget per line, so it stays easy to read and to edit by hand.
    public func fileData() -> Data {
        var lines = ["{", "  \"version\": \(Self.version),",
                     "  \"columns\": \(PanelOrientation.landscape.grid.columns),",
                     "  \"rows\": \(PanelOrientation.landscape.grid.rows),", "  \"pages\": ["]
        for (pageIndex, page) in pages.enumerated() {
            lines.append("    {")
            lines.append("      \"name\": \(JSONText.string(page.name)),")
            if page.widgets.isEmpty {
                lines.append("      \"widgets\": []")
            } else {
                lines.append("      \"widgets\": [")
                for (index, widget) in page.widgets.enumerated() {
                    lines.append("        " + JSONText.widget(widget) + (index < page.widgets.count - 1 ? "," : ""))
                }
                lines.append("      ]")
            }
            lines.append("    }" + (pageIndex < pages.count - 1 ? "," : ""))
        }
        lines += ["  ]", "}"]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}

/// Writes compact JSON with a space after colons and commas, keys in a fixed order.
enum JSONText {
    static func widget(_ widget: PanelWidget) -> String {
        var fields = ["\"kind\": \(string(widget.kind))", "\"frame\": \(rect(widget.frame))",
                      "\"portrait\": \(rect(widget.portrait))"]
        if let minutes = widget.timerMinutes { fields.append("\"timerMinutes\": \(minutes)") }
        if let calendars = widget.calendars {
            fields.append("\"calendars\": [" + calendars.map(string).joined(separator: ", ") + "]")
        }
        if let button = widget.button {
            let action = (try? JSONEncoder().encode(button.action))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) }
                .map(value) ?? "{}"
            fields.append("\"button\": {\"title\": \(string(button.title)), \"icon\": \(string(button.icon)), "
                + "\"color\": \(string(button.color)), \"action\": \(action)}")
        }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    static func rect(_ rect: GridRect) -> String { "[\(rect.x), \(rect.y), \(rect.width), \(rect.height)]" }

    static func string(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    /// Any value JSONSerialization reads, with sorted keys.
    static func value(_ value: Any) -> String {
        switch value {
        case let object as [String: Any]:
            return "{" + object.keys.sorted().map { "\(string($0)): \(self.value(object[$0] ?? NSNull()))" }
                .joined(separator: ", ") + "}"
        case let array as [Any]:
            return "[" + array.map { self.value($0) }.joined(separator: ", ") + "]"
        case let text as String:
            return string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return (try? JSONSerialization.data(withJSONObject: number, options: .fragmentsAllowed))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "0"
        default:
            return "null"
        }
    }
}
