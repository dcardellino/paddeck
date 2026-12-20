import Foundation
import Testing
@testable import PadDeckAgentCore
@testable import PadDeckKit

/// Records the layouts a store reports, from any thread.
final class LayoutChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var tags: [String] = []

    func record(_ current: LayoutStore.Current) { lock.withLock { tags.append(current.tag) } }
    var all: [String] { lock.withLock { tags } }
}

@Suite("Layout store")
struct LayoutStoreTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-layout-\(UUID().uuidString)")
    let builtIn: Data
    let store: LayoutStore
    let changes = LayoutChanges()

    init() throws {
        let builtIn = try Data(contentsOf: staticFolder.appendingPathComponent("layout.json"))
        self.builtIn = builtIn
        store = LayoutStore(url: folder.appendingPathComponent("layout.json")) { builtIn }
        store.onChange = { [changes] in changes.record($0) }
        store.writeGrace = 0
    }

    var file: URL { folder.appendingPathComponent("layout.json") }

    @Test func servesTheBuiltInScreensUntilTheUserSavesTheirOwn() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(store.current == LayoutStore.Current(data: builtIn, tag: LayoutStore.tag(for: builtIn), isCustom: false,
                                                     problem: nil))
        var layout = store.layout()
        #expect(layout.pages.count == 5)
        layout.pages[0].name = "Start"
        try store.save(layout)
        #expect(store.current.isCustom)
        #expect(store.current.data == layout.fileData())
        #expect(try Data(contentsOf: file) == layout.fileData())
        #expect(changes.all == [store.current.tag])

        // Saving the same screens again, or looking at an unchanged file, isn't a change.
        try store.save(layout)
        #expect(!store.reload())
        #expect(changes.all.count == 1)
        #expect(store.layout() == layout)
        #expect(store.builtInLayout()?.pages.first?.name == "Home")

        try store.reset()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.current.tag == LayoutStore.tag(for: builtIn))
        #expect(changes.all.count == 2)
        #expect(throws: (any Error).self) { try store.save(PanelLayout(pages: [])) }
    }

    /// The editor may save while the terminal agent is the one running, and people can edit the file by hand.
    @Test func noticesChangesFromOtherProcesses() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var layout = try PanelLayout(data: builtIn)
        layout.pages.removeLast()
        try layout.fileData().write(to: file)
        #expect(store.reload())
        #expect(store.current.isCustom)
        #expect(store.layout().pages.count == 4)

        // A file that can't be read leaves the built-in screens, and says why.
        try Data("{ not json".utf8).write(to: file)
        #expect(store.reload())
        #expect(!store.current.isCustom)
        #expect(store.current.data == builtIn)
        #expect(store.current.problem?.contains("couldn't be read") == true)
        try Data(#"{"pages": []}"#.utf8).write(to: file)
        #expect(store.reload())
        #expect(store.current.problem?.contains("it has no pages") == true)
        try Data(#"{"pages": [{"name": "A", "widgets": [{"kind": "clock", "frame": [0, 0, 4]}]}]}"#.utf8).write(to: file)
        #expect(store.reload())
        #expect(store.current.problem?.contains("pages[0].widgets[0].frame") == true)

        try FileManager.default.removeItem(at: file)
        #expect(store.reload())
        #expect(store.current.problem == nil)
        #expect(changes.all.count == 5)

        // A file that was just written and can't be read yet may be half written: it waits for the next look.
        store.writeGrace = 60
        try Data(#"{"pages": [{"name": "#.utf8).write(to: file)
        #expect(!store.reload())
        #expect(store.current.problem == nil)
        try layout.fileData().write(to: file)
        #expect(store.reload())
        #expect(store.layout().pages.count == 4)
    }

    @Test func watchesTheFile() async throws {
        defer {
            store.stopWatching()
            try? FileManager.default.removeItem(at: folder)
        }
        store.startWatching(every: 0.1, queue: DispatchQueue(label: "layout-test"))
        var layout = store.layout()
        layout.pages[1].name = "Stats"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try layout.fileData().write(to: file)
        let deadline = Date().addingTimeInterval(3)
        while changes.all.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(changes.all == [LayoutStore.tag(for: layout.fileData())])
    }
}
