import Foundation
import Testing
@testable import PadDeckKit

/// The web panel's screens as the agent serves and the Mac's editor changes them.
@Suite("Panel layout")
struct PanelLayoutTests {
    static let builtInURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/PadDeckAgentCore/Web/Static/layout.json")

    func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> GridRect {
        GridRect(x: x, y: y, width: width, height: height)
    }

    /// The built-in screens are written the way the editor saves, so reading and saving them changes nothing.
    @Test func readsAndWritesTheBuiltInLayoutUnchanged() throws {
        let data = try Data(contentsOf: Self.builtInURL)
        let layout = try PanelLayout(data: data)
        #expect(layout.pages.map(\.name) == ["Home", "System", "Deck", "AI", "Today"])
        #expect(layout.problems() == [])
        #expect(layout.fileData() == data)
        let text = String(decoding: layout.fileData(), as: UTF8.self)
        #expect(!text.contains("\"id\""), "editing ids stay out of the file")
        #expect(text.contains(#"{"kind": "button", "frame": [5, 3, 2, 2], "portrait": [4, 5, 2, 2], "button": {"title": "Play/Pause", "icon": "playpause.fill", "color": "pink", "action": {"media": {"command": "playPause"}}}}"#))
    }

    @Test func readsWhatAPersonMightWrite() throws {
        let layout = try PanelLayout(data: Data("""
        {"pages": [{"name": "Mine", "widgets": [
          {"kind": "clock", "frame": [0, 0, 4, 2]},
          {"kind": "someday", "frame": [4, 0, 2, 2], "portrait": [0, 2, 2, 2]},
          {"kind": "button", "frame": [6, 0, 2, 2], "portrait": [2, 2, 2, 2],
           "button": {"action": {"keystroke": {"combo": {"key": "k", "modifiers": ["command"]}}}}}
        ]}]}
        """.utf8))
        let widgets = layout.pages[0].widgets
        #expect(widgets[0].portrait == rect(0, 0, 4, 2), "the panel uses the landscape spot when there's no other")
        #expect(widgets[1].kind == "someday")
        #expect(widgets[1].displayName == "someday")
        #expect(widgets[2].button == PanelButton(title: "", icon: "square.fill", color: "graphite",
                                                 action: .keystroke(combo: KeyCombo(key: "k", modifiers: [.command]))))
        #expect(try PanelLayout(data: layout.fileData()) == layout)

        #expect(throws: (any Error).self) { try PanelLayout(data: Data(#"{"version": 2, "pages": []}"#.utf8)) }
        #expect(throws: (any Error).self) { try PanelLayout(data: Data(#"{"pages": [{"widgets": [{"kind": "clock", "frame": [0, 0, 4]}]}]}"#.utf8)) }
    }

    /// A Calendar widget shows all calendars, or the ones chosen for it; the agent reads what any widget shows.
    @Test func calendarWidgetsChooseCalendars() throws {
        let layout = try PanelLayout(data: Data("""
        {"pages": [{"name": "Days", "widgets": [
          {"kind": "calendar", "frame": [0, 0, 6, 5], "calendars": ["google:team@group.calendar.google.com", "mac:A1"]},
          {"kind": "calendar", "frame": [6, 0, 6, 5], "calendars": []},
          {"kind": "clock", "frame": [0, 5, 4, 3], "calendars": ["mac:ignored"]}
        ]}, {"name": "More", "widgets": [{"kind": "calendar", "frame": [0, 0, 6, 5]}]}]}
        """.utf8))
        let widgets = layout.pages[0].widgets
        #expect(widgets[0].calendars == ["google:team@group.calendar.google.com", "mac:A1"])
        #expect(widgets[1].calendars == [])
        #expect(layout.pages[1].widgets[0].calendars == nil)
        let text = String(decoding: layout.fileData(), as: UTF8.self)
        #expect(text.contains(#"{"kind": "calendar", "frame": [0, 0, 6, 5], "portrait": [0, 0, 6, 5], "calendars": ["google:team@group.calendar.google.com", "mac:A1"]}"#))
        #expect(text.contains(#""calendars": []"#))
        #expect(text.contains(#"{"kind": "calendar", "frame": [0, 0, 6, 5], "portrait": [0, 0, 6, 5]}"#))
        #expect(try PanelLayout(data: layout.fileData()) == layout)
        var changed = layout
        changed.pages[0].widgets[1].calendars = ["mac:A1"]
        #expect(changed != layout)

        #expect(CalendarSelection(layout) == CalendarSelection(
            all: true, chosen: ["google:team@group.calendar.google.com", "mac:A1"]))
        #expect(CalendarSelection(PanelLayout(pages: [layout.pages[0]])).all == false)
        #expect(CalendarSelection(PanelLayout(pages: [PanelPage(name: "Empty")])) == CalendarSelection())
        #expect(CalendarSelection(try PanelLayout(data: Data(contentsOf: Self.builtInURL))) == .everything)
    }

    @Test func findsWhatWouldLookWrong() {
        let layout = PanelLayout(pages: [
            PanelPage(name: "Home", widgets: [
                PanelWidget(kind: "clock", frame: rect(0, 0, 4, 3), portrait: rect(0, 0, 4, 2)),
                PanelWidget(kind: "cpu", frame: rect(3, 2, 3, 3), portrait: rect(6, 0, 4, 2)),
            ]),
            PanelPage(name: " "),
        ])
        #expect(layout.problems() == [
            "“Home”: Clock and CPU overlap in landscape.",
            "“Home”: CPU doesn't fit the portrait grid.",
            "“ ” has no name.",
        ])
        #expect(PanelLayout(pages: []).problems() == ["There are no pages."])
    }

    /// New widgets go to the first free spot in each orientation, at their usual size, or smaller when that's all
    /// there's room for.
    @Test func placesNewWidgetsWhereThereIsRoom() throws {
        var layout = PanelLayout(pages: [PanelPage(name: "Home")])
        let page = layout.pages[0].id
        let result1 = layout.addWidget("clock", toPage: page)
        let clock = try #require(result1)
        var widget = try #require(layout.pages[0].widgets.first { $0.id == clock })
        #expect(widget.frame == rect(0, 0, 4, 3))
        #expect(widget.portrait == rect(0, 0, 4, 2))

        let result2 = layout.addWidget("button", toPage: page)
        let button = try #require(result2)
        widget = try #require(layout.pages[0].widgets.first { $0.id == button })
        #expect(widget.frame == rect(4, 0, 2, 2))
        #expect(widget.portrait == rect(4, 0, 2, 2))
        #expect(widget.button == .new)
        let result3 = layout.addWidget("timer", toPage: page)
        let timer = try #require(result3)
        #expect(layout.pages[0].widgets.first { $0.id == timer }?.timerMinutes == 25)

        // Fill the landscape grid but a 3 × 1 strip at the bottom: a clock (usually 4 × 3) still fits there, smaller.
        layout.pages[0].widgets = [PanelWidget(kind: "disks", frame: rect(0, 0, 12, 7), portrait: rect(0, 0, 8, 6)),
                                   PanelWidget(kind: "volume", frame: rect(3, 7, 9, 1), portrait: rect(0, 6, 8, 1))]
        let result4 = layout.addWidget("clock", toPage: page)
        let small = try #require(result4)
        widget = try #require(layout.pages[0].widgets.first { $0.id == small })
        #expect(widget.frame == rect(0, 7, 3, 1))
        #expect(widget.portrait == rect(0, 7, 4, 2))

        // No room for a calendar's smallest size (3 × 3) in landscape: nothing changes.
        let before = layout
        let result5 = layout.addWidget("calendar", toPage: page)
        #expect(result5 == nil)
        #expect(layout == before)
        #expect(layout.problems() == [])
    }

    @Test func copiesMovesAndRemovesWidgets() throws {
        var layout = try PanelLayout(data: Data(contentsOf: Self.builtInURL))
        let deck = layout.pages[2]
        let lock = try #require(deck.widgets.first { $0.button?.title == "Lock" })
        // The built-in pages use every cell.
        let result6 = layout.addWidget("button", toPage: deck.id)
        #expect(result6 == nil)

        let result7 = layout.addPage(named: "Extra")
        let extra = try #require(result7)
        let result8 = layout.copyWidget(lock.id, toPage: extra)
        let copy = try #require(result8)
        let copied = try #require(layout.pages.last?.widgets.first { $0.id == copy })
        #expect(copied.button == lock.button)
        #expect(copied.frame == rect(0, 0, 2, 2))
        #expect(copied.portrait == rect(0, 0, 2, 2))

        // The Deck page is full, so nothing moves there.
        let result9 = layout.moveWidget(copy, toPage: deck.id)
        #expect(!result9)
        #expect(layout.pages.last?.widgets.contains { $0.id == copy } == true)

        // Moving keeps the widget's id.
        layout.removeWidget(copy)
        let result10 = layout.moveWidget(lock.id, toPage: extra)
        #expect(result10)
        #expect(!layout.pages[2].widgets.contains { $0.id == lock.id })
        #expect(layout.pages.last?.widgets.map(\.id) == [lock.id])
        #expect(layout.problems() == [])
    }

    @Test func managesPages() throws {
        var layout = PanelLayout(pages: [PanelPage(name: "Home")])
        let home = layout.pages[0].id
        let result11 = layout.addWidget("clock", toPage: home)
        #expect(result11 != nil)
        let result12 = layout.addPage()
        let second = try #require(result12)
        #expect(layout.pages.map(\.name) == ["Home", "Page"])
        _ = layout.addPage()
        #expect(layout.pages.map(\.name) == ["Home", "Page", "Page 2"])

        let result13 = layout.duplicatePage(home)
        let copy = try #require(result13)
        #expect(layout.pages.map(\.name) == ["Home", "Home 2", "Page", "Page 2"])
        let copied = try #require(layout.pages.first { $0.id == copy })
        #expect(copied.widgets == layout.pages[0].widgets)
        #expect(copied.widgets[0].id != layout.pages[0].widgets[0].id)

        let result14 = layout.removePage(second)
        #expect(result14)
        while layout.addPage() != nil {}
        #expect(layout.pages.count == PanelLayout.maximumPages)
        for page in layout.pages.dropFirst() {
            let removed = layout.removePage(page.id)
            #expect(removed)
        }
        let result15 = layout.removePage(home)
        #expect(!result15, "the last page stays")
        #expect(layout.pages.map(\.name) == ["Home"])
    }

    /// Every kind of widget fits the grids at its usual and smallest size.
    @Test func widgetSizesFitTheGrids() {
        for kind in PanelWidgetKind.all {
            for orientation in PanelOrientation.allCases {
                let usual = kind.usualSize(in: orientation)
                #expect(usual.columns <= orientation.grid.columns && usual.rows <= orientation.grid.rows, "\(kind.kind)")
                #expect(kind.minimum.columns <= usual.columns && kind.minimum.rows <= usual.rows, "\(kind.kind)")
            }
        }
    }
}
