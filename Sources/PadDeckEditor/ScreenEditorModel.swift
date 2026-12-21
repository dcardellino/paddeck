#if os(macOS)
import Foundation
import PadDeckKit
import SwiftUI

/// Where the editor reads and saves the screens. The menu-bar app connects it to the agent's layout store.
public struct ScreenStorage: Sendable {
    public struct Loaded: Sendable {
        public var layout: PanelLayout
        /// Whether these are the person's own screens rather than the built-in ones.
        public var isCustom: Bool
        /// Why their saved screens couldn't be read, if they couldn't.
        public var problem: String?

        public init(layout: PanelLayout, isCustom: Bool, problem: String? = nil) {
            self.layout = layout
            self.isCustom = isCustom
            self.problem = problem
        }
    }

    public var load: @Sendable () -> Loaded
    public var save: @Sendable (PanelLayout) throws -> Void
    /// Goes back to the built-in screens and returns them.
    public var reset: @Sendable () throws -> Loaded

    public init(load: @escaping @Sendable () -> Loaded, save: @escaping @Sendable (PanelLayout) throws -> Void,
                reset: @escaping @Sendable () throws -> Loaded) {
        self.load = load
        self.save = save
        self.reset = reset
    }
}

/// Where the editor gets the calendars a Calendar widget can show. The menu-bar app connects it to the agent.
public struct CalendarProvider {
    /// Lists them, without asking macOS for access.
    public var list: @Sendable () async -> CalendarChoices
    /// Asks macOS whether PadDeck may read this Mac's calendars: macOS shows its prompt on the Mac.
    public var requestMacAccess: @Sendable () async -> Void
    /// Opens the window that connects Google.
    public var setUpGoogle: @MainActor () -> Void

    public init(list: @escaping @Sendable () async -> CalendarChoices,
                requestMacAccess: @escaping @Sendable () async -> Void = {},
                setUpGoogle: @escaping @MainActor () -> Void = {}) {
        self.list = list
        self.requestMacAccess = requestMacAccess
        self.setUpGoogle = setUpGoogle
    }
}

/// The editor's state. Every change can be undone and is saved a moment later, so the iPads follow along.
@MainActor
public final class ScreenEditorModel: ObservableObject {
    @Published public private(set) var layout: PanelLayout
    @Published public var pageID: UUID? {
        didSet { if oldValue != pageID { selection = nil } }
    }
    /// The selected widget, on the current page.
    @Published public var selection: UUID?
    @Published public var orientation: PanelOrientation = .landscape
    @Published public private(set) var isCustom: Bool
    @Published public private(set) var problem: String?
    @Published public private(set) var saveError: String?
    /// A short note, such as why a widget didn't fit.
    @Published public var notice: String?
    /// Whether the agent runs shell-command buttons (a setting in the menu).
    @Published public var allowsShellCommands: Bool
    /// The calendars a Calendar widget can show, once listed.
    @Published public private(set) var calendarChoices: CalendarChoices?

    private let storage: ScreenStorage
    private let calendars: CalendarProvider?
    /// Counts listings of the calendars: the newest one's answer is the one shown.
    private var calendarListings = 0
    private var undoStack: [PanelLayout] = []
    private var redoStack: [PanelLayout] = []
    private var lastChange: (key: String, at: Date)?
    private var unsaved = false
    private var saveTask: Task<Void, Never>?
    /// How long after a change it's saved, in nanoseconds: typing a title saves once, not on every key.
    var saveDelay: UInt64 = 400_000_000

    /// `calendars` gives the calendars a Calendar widget can show: the menu-bar app asks the agent.
    public init(storage: ScreenStorage, allowsShellCommands: Bool = false, calendars: CalendarProvider? = nil) {
        self.storage = storage
        self.calendars = calendars
        let loaded = storage.load()
        layout = loaded.layout
        isCustom = loaded.isCustom
        problem = loaded.problem
        pageID = loaded.layout.pages.first?.id
        self.allowsShellCommands = allowsShellCommands
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var page: PanelPage? { layout.pages.first { $0.id == pageID } ?? layout.pages.first }
    public var selectedWidget: PanelWidget? { page?.widgets.first { $0.id == selection } }

    public func widget(_ id: UUID) -> PanelWidget? {
        layout.pages.lazy.flatMap(\.widgets).first { $0.id == id }
    }

    // MARK: Changes

    /// Makes a change. Changes with the same `key` in quick succession, like typing a title, undo together.
    public func change(_ key: String? = nil, _ edit: (inout PanelLayout) -> Void) {
        var next = layout
        edit(&next)
        guard next != layout else { return }
        let now = Date()
        let continues = key != nil && lastChange?.key == key && now.timeIntervalSince(lastChange?.at ?? .distantPast) < 1.5
        if !continues {
            undoStack.append(layout)
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        lastChange = key.map { ($0, now) }
        redoStack.removeAll()
        layout = next
        scheduleSave()
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(layout)
        layout = previous
        lastChange = nil
        keepSelectionValid()
        scheduleSave()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(layout)
        layout = next
        lastChange = nil
        keepSelectionValid()
        scheduleSave()
    }

    /// Saves pending changes now, as when the window closes.
    public func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard unsaved else { return }
        do {
            try storage.save(layout)
            unsaved = false
            isCustom = true
            problem = nil
            saveError = nil
        } catch {
            saveError = "PadDeck couldn't save your screens: \(error.localizedDescription)"
        }
    }

    /// Goes back to the built-in screens. Undo brings the person's own back.
    public func resetToBuiltIn() {
        saveTask?.cancel()
        do {
            let loaded = try storage.reset()
            undoStack.append(layout)
            redoStack.removeAll()
            lastChange = nil
            unsaved = false
            layout = loaded.layout
            isCustom = loaded.isCustom
            problem = nil
            saveError = nil
            keepSelectionValid()
        } catch {
            saveError = "PadDeck couldn't go back to the built-in screens: \(error.localizedDescription)"
        }
    }

    private func scheduleSave() {
        unsaved = true
        saveTask?.cancel()
        let delay = saveDelay
        saveTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func keepSelectionValid() {
        if !layout.pages.contains(where: { $0.id == pageID }) { pageID = layout.pages.first?.id }
        if let selection, page?.widgets.contains(where: { $0.id == selection }) != true { self.selection = nil }
    }

    // MARK: Widgets

    public func addWidget(_ kind: PanelWidgetKind) {
        guard let page else { return }
        var added: UUID?
        change { added = $0.addWidget(kind.kind, toPage: page.id) }
        if let added {
            selection = added
        } else {
            notice = "“\(page.name)” has no room for the \(kind.name) widget. It needs \(kind.minimum.columns) × "
                + "\(kind.minimum.rows) free cells in landscape and in portrait."
        }
    }

    /// Whether the selected page has room for `rect` in the current orientation, besides the widget itself.
    public func canPlace(_ rect: GridRect, widget id: UUID) -> Bool {
        page?.isFree(rect, in: orientation, ignoring: id) ?? false
    }

    /// Moves or resizes a widget in the current orientation, if there's room.
    public func place(_ id: UUID, at rect: GridRect) {
        guard canPlace(rect, widget: id) else { return }
        let orientation = orientation
        updateWidget(id) { $0.setRect(rect, in: orientation) }
    }

    /// Moves the selected widget by a cell, as with the arrow keys.
    public func nudgeSelection(columns: Int, rows: Int) {
        guard let widget = selectedWidget else { return }
        var rect = widget.rect(in: orientation)
        rect.x += columns
        rect.y += rows
        place(widget.id, at: rect)
    }

    public func updateWidget(_ id: UUID, key: String? = nil, _ edit: (inout PanelWidget) -> Void) {
        change(key.map { "\(id)-\($0)" }) { layout in
            for page in layout.pages.indices {
                if let index = layout.pages[page].widgets.firstIndex(where: { $0.id == id }) {
                    edit(&layout.pages[page].widgets[index])
                }
            }
        }
    }

    public func removeSelected() {
        guard let selection else { return }
        change { $0.removeWidget(selection) }
        self.selection = nil
    }

    public func duplicateSelected() {
        guard let selection, let page else { return }
        var copy: UUID?
        change { copy = $0.copyWidget(selection, toPage: page.id) }
        if let copy { self.selection = copy } else { notice = "There's no room for a copy on “\(page.name)”." }
    }

    public func moveSelected(toPage target: UUID) {
        guard let selection, let name = layout.pages.first(where: { $0.id == target })?.name else { return }
        var moved = false
        change { moved = $0.moveWidget(selection, toPage: target) }
        if moved {
            pageID = target
            self.selection = selection
        } else {
            notice = "There's no room for it on “\(name)”."
        }
    }

    // MARK: Calendars

    /// Lists the calendars there are to choose from, again.
    public func refreshCalendarChoices() async {
        guard let calendars else { return }
        calendarListings += 1
        let listing = calendarListings
        let choices = await calendars.list()
        if listing == calendarListings { calendarChoices = choices }
    }

    /// Asks macOS whether PadDeck may read this Mac's calendars (macOS shows its prompt), then lists them again.
    public func requestMacCalendarAccess() async {
        guard let calendars else { return }
        await calendars.requestMacAccess()
        await refreshCalendarChoices()
    }

    /// Opens the window that connects Google.
    public func setUpGoogle() {
        calendars?.setUpGoogle()
    }

    /// Shows every calendar on a Calendar widget, or starts choosing, with the calendars it shows now.
    public func setShowsAllCalendars(_ all: Bool, widget id: UUID) {
        let shownByAll = calendarChoices?.shownByAll ?? []
        updateWidget(id) { widget in
            if all {
                widget.calendars = nil
            } else if widget.calendars == nil {
                widget.calendars = shownByAll
            }
        }
    }

    /// Adds a calendar to the ones a Calendar widget shows, or takes it away.
    public func setCalendar(_ calendarID: String, shown: Bool, widget id: UUID) {
        let choices = calendarChoices
        updateWidget(id) { widget in
            var chosen = (widget.calendars ?? choices?.shownByAll ?? []).filter { $0 != calendarID }
            if shown { chosen.append(calendarID) }
            // In the order they're listed in; ones that aren't listed stay, at the end.
            let listed = choices?.calendars.map(\.id) ?? []
            widget.calendars = listed.filter(chosen.contains) + chosen.filter { !listed.contains($0) }
        }
    }

    /// The calendars a widget chose that are gone: their account was listed, and they weren't in it.
    public func missingCalendars(widget id: UUID) -> [String] {
        guard let chosen = widget(id)?.calendars, let choices = calendarChoices else { return [] }
        let listed = Set(choices.calendars.map(\.id))
        return chosen.filter { calendarID in
            if listed.contains(calendarID) { return false }
            // Otherwise it may only be out of reach for now.
            if CalendarID.isMac(calendarID) { return choices.macAccess == .granted }
            if CalendarID.isGoogle(calendarID) { return choices.google == .ok }
            return true
        }
    }

    public func forgetMissingCalendars(widget id: UUID) {
        let missing = Set(missingCalendars(widget: id))
        guard !missing.isEmpty else { return }
        updateWidget(id) { $0.calendars?.removeAll { missing.contains($0) } }
    }

    // MARK: Pages

    public func addPage() {
        var added: UUID?
        change { added = $0.addPage() }
        if let added { pageID = added } else { notice = "The panel shows up to \(PanelLayout.maximumPages) pages." }
    }

    public func duplicatePage(_ id: UUID) {
        var copy: UUID?
        change { copy = $0.duplicatePage(id) }
        if let copy { pageID = copy } else { notice = "The panel shows up to \(PanelLayout.maximumPages) pages." }
    }

    public func removePage(_ id: UUID) {
        guard let index = layout.pageIndex(id) else { return }
        change { _ = $0.removePage(id) }
        if pageID == id || !layout.pages.contains(where: { $0.id == pageID }) {
            pageID = layout.pages[max(0, min(index, layout.pages.count - 1))].id
        }
    }

    public func renamePage(_ id: UUID, to name: String) {
        change("name-\(id)") { layout in
            if let index = layout.pageIndex(id) { layout.pages[index].name = String(name.prefix(30)) }
        }
    }

    public func movePages(from source: IndexSet, to destination: Int) {
        change { $0.pages.move(fromOffsets: source, toOffset: destination) }
    }
}
#endif
