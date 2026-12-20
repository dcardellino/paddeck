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

@MainActor
@Suite("Screen editor")
struct ScreenEditorTests {
    let memory: MemoryStorage
    let model: ScreenEditorModel

    init() throws {
        memory = try MemoryStorage()
        model = ScreenEditorModel(storage: memory.storage)
        model.saveDelay = 0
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

    /// Renders the editor offscreen, for looking at: set PADDECK_EDITOR_SNAPSHOTS to a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PADDECK_EDITOR_SNAPSHOTS"] != nil))
    func rendersTheEditor() throws {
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
    }

    private func render(_ name: String, appearance: NSAppearance.Name, to folder: URL) throws {
        let size = CGSize(width: 1240, height: 780)
        let hosting = NSHostingView(rootView: ScreenEditorView(model: model).frame(width: size.width, height: size.height))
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
