#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PadDeckEditor
@testable import PadDeckKit

/// Screens kept in memory, standing in for the agent's layout store.
final class MemoryStorage: @unchecked Sendable {
    private let lock = NSLock()
    let builtIn: PanelLayout
    private var own: PanelLayout?
    private var saves: [PanelLayout] = []

    init() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/PadDeckAgentCore/Web/Static/layout.json")
        builtIn = try PanelLayout(data: Data(contentsOf: url))
    }

    var saved: [PanelLayout] { lock.withLock { saves } }

    var storage: ScreenStorage {
        ScreenStorage(
            load: { self.lock.withLock { .init(layout: self.own ?? self.builtIn, isCustom: self.own != nil) } },
            save: { layout in self.lock.withLock { self.saves.append(layout); self.own = layout } },
            reset: { self.lock.withLock { self.own = nil; return .init(layout: self.builtIn, isCustom: false) } })
    }
}

/// Counts calls, from any thread.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int { lock.withLock { calls } }

    func record() { lock.withLock { calls += 1 } }
}

@MainActor
@Suite("Screen editor")
struct ScreenEditorTests {
    let memory: MemoryStorage
    let model: ScreenEditorModel

    /// What the agent might list: two calendars on the Mac, two in Google (one not ticked in Google Calendar).
    nonisolated static let calendars = CalendarChoices(calendars: [
        CalendarChoice(id: "mac:home", name: "Home", color: "#34C759", source: .mac, account: "iCloud", inAll: true),
        CalendarChoice(id: "mac:work", name: "Work", color: "#FF9500", source: .mac, account: "iCloud", inAll: true),
        CalendarChoice(id: "google:jane@example.com", name: "Jane", color: "#9FE1E7", source: .google,
                       account: "jane@example.com", inAll: true),
        CalendarChoice(id: "google:holidays", name: "Holidays", color: "#16A765", source: .google,
                       account: "jane@example.com", inAll: false),
    ], macAccess: .granted, google: .ok, googleAccount: "jane@example.com")

    init() throws {
        memory = try MemoryStorage()
        model = ScreenEditorModel(storage: memory.storage, calendars: CalendarProvider(list: { Self.calendars }))
        model.saveDelay = 0
    }

    func calendarWidget() throws -> UUID {
        let today = try #require(model.layout.pages.first { $0.name == "Today" })
        return try #require(today.widgets.first { $0.kind == "calendar" }?.id)
    }

    func settle() async {
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    @Test func addsWidgetsAndSavesAMomentLater() async throws {
        model.saveDelay = 150_000_000
        #expect(!model.isCustom)
        model.addPage()
        #expect(model.page?.name == "Page")
        model.addWidget(try #require(PanelWidgetKind.named("button")))
        let button = try #require(model.selectedWidget)
        #expect(button.button == .new)
        #expect(memory.saved.isEmpty, "saved a moment later, once")
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(memory.saved.count == 1)
        #expect(memory.saved.last == model.layout)
        #expect(model.isCustom)
    }

    /// Widgets only land on free cells inside the grid, in the orientation being arranged.
    @Test func placesWidgetsOnlyWhereThereIsRoom() async throws {
        model.pageID = model.layout.pages[2].id
        let deck = try #require(model.page)
        let previous = deck.widgets[0]
        let next = deck.widgets[2]
        #expect(!model.canPlace(next.frame, widget: previous.id), "taken")
        model.place(previous.id, at: next.frame)
        #expect(model.page == deck)

        model.addPage()
        model.addWidget(try #require(PanelWidgetKind.named("clock")))
        let clock = try #require(model.selectedWidget)
        #expect(clock.frame == GridRect(x: 0, y: 0, width: 4, height: 3))
        model.nudgeSelection(columns: 1, rows: 0)
        #expect(model.selectedWidget?.frame == GridRect(x: 1, y: 0, width: 4, height: 3))
        model.nudgeSelection(columns: 0, rows: -1)
        #expect(model.selectedWidget?.frame.y == 0, "stays inside the grid")
        model.orientation = .portrait
        model.place(clock.id, at: GridRect(x: 2, y: 5, width: 6, height: 3))
        #expect(model.selectedWidget?.portrait == GridRect(x: 2, y: 5, width: 6, height: 3))
        #expect(model.selectedWidget?.frame == GridRect(x: 1, y: 0, width: 4, height: 3), "landscape spot unchanged")
        #expect(model.layout.problems() == [])
    }

    @Test func explainsWhenAPageIsFull() throws {
        model.addWidget(try #require(PanelWidgetKind.named("calendar")))
        #expect(model.notice == "“Home” has no room for the Calendar widget. It needs 3 × 3 free cells in landscape "
            + "and in portrait.")
        #expect(!model.canUndo, "nothing changed")
    }

    /// Typing a page name is one step to undo, not one per key.
    @Test func undoesAndRedoes() async throws {
        let home = try #require(model.page)
        for name in ["S", "St", "Sta", "Start"] { model.renamePage(home.id, to: name) }
        model.addPage()
        #expect(model.layout.pages.map(\.name) == ["Start", "System", "Deck", "AI", "Today", "Page"])
        model.undo()
        #expect(model.layout.pages.count == 5)
        model.undo()
        #expect(model.layout.pages[0].name == "Home")
        #expect(!model.canUndo)
        model.redo()
        #expect(model.layout.pages[0].name == "Start")
        await settle()
        #expect(memory.saved.last == model.layout)
    }

    @Test func goesBackToTheBuiltInScreensAndUndoBringsTheirsBack() async throws {
        model.renamePage(try #require(model.page).id, to: "Desk")
        await settle()
        #expect(model.isCustom)
        model.resetToBuiltIn()
        #expect(!model.isCustom)
        #expect(model.layout == memory.builtIn)
        model.undo()
        await settle()
        #expect(model.layout.pages[0].name == "Desk")
        #expect(memory.saved.last?.pages[0].name == "Desk")
        #expect(model.isCustom)
    }

    @Test func managesPagesAndKeepsOneSelected() throws {
        let deck = model.layout.pages[2]
        model.pageID = deck.id
        model.selection = deck.widgets[0].id
        model.removePage(deck.id)
        #expect(model.page?.name == "AI", "the next page")
        #expect(model.selection == nil)
        model.duplicatePage(try #require(model.page).id)
        #expect(model.page?.name == "AI 2")
        model.movePages(from: [4], to: 0)
        #expect(model.layout.pages.map(\.name) == ["Today", "Home", "System", "AI", "AI 2"])
        model.selection = model.page?.widgets.first?.id
        let moved = try #require(model.selectedWidget)
        model.addPage()
        let empty = try #require(model.page)
        model.pageID = model.layout.pages[4].id
        model.selection = moved.id
        model.moveSelected(toPage: empty.id)
        #expect(model.page?.id == empty.id)
        #expect(model.page?.widgets.map(\.id) == [moved.id])
    }

    @Test func knowsKeyNamesTheAgentReads() {
        #expect(KeyNames.combo(keyCode: 0x15, characters: "4", flags: [.command, .shift])
            == KeyCombo(key: "4", modifiers: [.shift, .command]))
        #expect(KeyNames.combo(keyCode: 0x35, characters: "\u{1b}", flags: []) == KeyCombo(key: "escape"))
        #expect(KeyNames.combo(keyCode: 0x31, characters: " ", flags: .command) == KeyCombo(key: "space", modifiers: [.command]))
        #expect(KeyNames.combo(keyCode: 0x7E, characters: nil, flags: [.control, .function])
            == KeyCombo(key: "up", modifiers: [.control]))
        #expect(KeyNames.display(KeyCombo(key: "4", modifiers: [.command, .shift])) == "⇧⌘4")
        #expect(KeyNames.display(KeyCombo(key: "esc")) == "⎋")
        #expect(KeyNames.isValid("f5") && KeyNames.isValid("k") && !KeyNames.isValid("ctrl"))
    }

    @Test func choosesTheCalendarsAWidgetShows() async throws {
        let id = try calendarWidget()
        #expect(model.widget(id)?.calendars == nil)
        await model.refreshCalendarChoices()
        #expect(model.calendarChoices == Self.calendars)

        // Choosing starts with what "All calendars" shows, so the iPad shows the same until a box is unticked.
        model.setShowsAllCalendars(false, widget: id)
        #expect(model.widget(id)?.calendars == ["mac:home", "mac:work", "google:jane@example.com"])
        model.setCalendar("google:holidays", shown: true, widget: id)
        model.setCalendar("mac:work", shown: false, widget: id)
        #expect(model.widget(id)?.calendars == ["mac:home", "google:jane@example.com", "google:holidays"])
        model.setShowsAllCalendars(false, widget: id)
        #expect(model.widget(id)?.calendars == ["mac:home", "google:jane@example.com", "google:holidays"])
        await settle()
        #expect(String(decoding: try #require(memory.saved.last).fileData(), as: UTF8.self)
            .contains(#""calendars": ["mac:home", "google:jane@example.com", "google:holidays"]"#))

        model.undo()
        #expect(model.widget(id)?.calendars == ["mac:home", "mac:work", "google:jane@example.com", "google:holidays"])
        model.setShowsAllCalendars(true, widget: id)
        #expect(model.widget(id)?.calendars == nil)
        #expect(model.missingCalendars(widget: id) == [])
    }

    @Test func forgetsCalendarsThatAreGone() async throws {
        // Google can't be reached: its calendars may only be out of reach. The Mac's list is complete.
        let offline = CalendarChoices(calendars: Self.calendars.calendars.filter { $0.source == .mac },
                                      macAccess: .granted, google: .unavailable, googleAccount: "jane@example.com",
                                      googleProblem: "No internet.")
        let model = ScreenEditorModel(storage: memory.storage, calendars: CalendarProvider(list: { offline }))
        model.saveDelay = 0
        let id = try calendarWidget()
        model.updateWidget(id) { $0.calendars = ["mac:home", "mac:old", "google:jane@example.com", "typo"] }
        #expect(model.missingCalendars(widget: id) == [], "nothing is known to be gone before the list is read")
        await model.refreshCalendarChoices()
        #expect(model.missingCalendars(widget: id) == ["mac:old", "typo"])
        model.forgetMissingCalendars(widget: id)
        #expect(model.widget(id)?.calendars == ["mac:home", "google:jane@example.com"])

        #expect(CalendarPicker.hints(offline)
                == [CalendarPicker.Hint(text: "Google’s calendars couldn’t be listed just now: No internet.")])
        #expect(CalendarPicker.isIncomplete(offline))
        #expect(CalendarPicker.hints(Self.calendars) == [])
        #expect(!CalendarPicker.isIncomplete(Self.calendars))
        #expect(CalendarPicker.hints(CalendarChoices(macAccess: .denied)).map(\.fix) == [.openPrivacySettings])
        #expect(CalendarPicker.hints(CalendarChoices(macAccess: .unavailable)) == [])
        #expect(CalendarPicker.hints(nil) == [])
        #expect(CalendarPicker.groups(Self.calendars.calendars).map(\.title)
                == ["This Mac · iCloud", "Google · jane@example.com"])
    }

    /// Nothing to choose from yet: the editor asks macOS for the Mac's calendars, and opens the Google window.
    @Test func asksForTheMacsCalendarsAndOffersGoogle() async throws {
        let mac = Recorder()
        let google = Recorder()
        let provider = CalendarProvider(
            list: { mac.count > 0 ? CalendarChoices(calendars: Self.calendars.calendars.filter { $0.source == .mac },
                                                   macAccess: .granted, google: .notConnected)
                : CalendarChoices(macAccess: .notDetermined, google: .notConnected) },
            requestMacAccess: { mac.record() },
            setUpGoogle: { google.record() })
        let model = ScreenEditorModel(storage: memory.storage, calendars: provider)
        await model.refreshCalendarChoices()
        #expect(model.calendarChoices?.calendars.isEmpty == true)
        #expect(CalendarPicker.hints(model.calendarChoices).map(\.fix) == [.allowMac, .setUpGoogle])

        await model.requestMacCalendarAccess()
        #expect(mac.count == 1)
        #expect(model.calendarChoices?.calendars.map(\.name) == ["Home", "Work"])
        #expect(CalendarPicker.hints(model.calendarChoices).map(\.fix) == [.setUpGoogle])
        model.setUpGoogle()
        #expect(google.count == 1)
    }

    /// Renders the editor offscreen, for looking at: set PADDECK_EDITOR_SNAPSHOTS to a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PADDECK_EDITOR_SNAPSHOTS"] != nil))
    func rendersTheEditor() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PADDECK_EDITOR_SNAPSHOTS"] ?? "/tmp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        model.allowsShellCommands = false

        try render("1-home", appearance: .darkAqua, to: folder)
        model.pageID = model.layout.pages[2].id
        model.selection = model.page?.widgets.first { $0.button?.title == "Terminal" }?.id
        try render("2-deck-app-button", appearance: .darkAqua, to: folder)
        try render("3-deck-app-button-light", appearance: .aqua, to: folder)
        model.selection = model.page?.widgets.first { $0.button?.title == "Screenshot" }?.id
        try render("4-deck-key-button", appearance: .darkAqua, to: folder)
        model.pageID = model.layout.pages[3].id
        model.orientation = .portrait
        model.selection = model.page?.widgets.first { $0.kind == "aiUsage" }?.id
        try render("5-ai-portrait", appearance: .darkAqua, to: folder)
        model.selection = nil
        model.notice = "“AI” has no room for the Calendar widget. It needs 3 × 3 free cells in landscape and in portrait."
        try render("6-ai-portrait-notice", appearance: .darkAqua, to: folder)
        model.notice = nil
        model.orientation = .landscape
        let calendar = try calendarWidget()
        model.pageID = model.layout.pages.first { $0.name == "Today" }?.id
        model.selection = calendar
        await model.refreshCalendarChoices()
        try render("7-calendar-all", appearance: .darkAqua, to: folder)
        model.setShowsAllCalendars(false, widget: calendar)
        model.setCalendar("mac:work", shown: false, widget: calendar)
        model.setCalendar("google:holidays", shown: true, widget: calendar)
        model.updateWidget(calendar) { $0.calendars?.append("mac:old") }
        try render("8-calendar-chosen", appearance: .darkAqua, to: folder)
        try render("9-calendar-chosen-light", appearance: .aqua, to: folder)

        // Nothing to choose from yet.
        let empty = ScreenEditorModel(storage: memory.storage, calendars: CalendarProvider(
            list: { CalendarChoices(macAccess: .notDetermined, google: .notConnected) }))
        empty.pageID = empty.layout.pages.first { $0.name == "Today" }?.id
        empty.selection = empty.page?.widgets.first { $0.kind == "calendar" }?.id
        await empty.refreshCalendarChoices()
        try render("10-calendar-needs-access", appearance: .darkAqua, to: folder, model: empty)
    }

    private func render(_ name: String, appearance: NSAppearance.Name, to folder: URL,
                        model: ScreenEditorModel? = nil) throws {
        let size = CGSize(width: 1240, height: 780)
        let hosting = NSHostingView(rootView: ScreenEditorView(model: model ?? self.model)
            .frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }
}
#endif
