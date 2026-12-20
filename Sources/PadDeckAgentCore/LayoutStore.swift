import CryptoKit
import Foundation
import PadDeckKit

/// The panel's screens: the user's own `layout.json` next to `agent.json`, or the built-in one when there is none.
///
/// The menu-bar app's screen editor saves here. The agent serves the result as `/layout.json` and tells open panels
/// when it changes, including when another process wrote the file: the editor while the terminal agent is the one
/// running, or a text editor.
public final class LayoutStore: @unchecked Sendable {
    public struct Current: Sendable, Equatable {
        public let data: Data
        /// The ETag the panel gets with it. It changes whenever the content does.
        public let tag: String
        /// Whether these are the user's own screens rather than the built-in ones.
        public let isCustom: Bool
        /// Why the user's file isn't used, when it can't be read.
        public let problem: String?
    }

    public static let fileName = "layout.json"

    public let url: URL
    private let builtIn: @Sendable () -> Data?
    private let lock = NSLock()
    private var _current: Current
    /// The file's modification date and size when it was last read.
    private var seen: [FileAttributeKey: AnyHashable]?
    private var timer: DispatchSourceTimer?
    private var _onChange: (@Sendable (Current) -> Void)?
    /// A file that can't be read and changed less than this long ago may still be being written: it's read again
    /// on the next look instead of replacing the screens.
    var writeGrace: TimeInterval = 1

    /// `builtIn` returns the built-in `layout.json` (from the agent's resources, or its web root while developing).
    public init(url: URL, builtIn: @escaping @Sendable () -> Data?) {
        self.url = url
        self.builtIn = builtIn
        _current = Self.fallback(builtIn(), problem: nil)
        _ = reload()
    }

    /// Called after the layout changed: on the watching queue, or on the thread that saved it.
    public var onChange: (@Sendable (Current) -> Void)? {
        get { lock.withLock { _onChange } }
        set { lock.withLock { _onChange = newValue } }
    }

    public var current: Current { lock.withLock { _current } }

    /// The screens the panel shows now.
    public func layout() -> PanelLayout {
        (try? PanelLayout(data: current.data)) ?? PanelLayout(pages: [PanelPage(name: "Home")])
    }

    public func builtInLayout() -> PanelLayout? {
        builtIn().flatMap { try? PanelLayout(data: $0) }
    }

    /// Saves the user's own screens and tells open panels.
    public func save(_ layout: PanelLayout) throws {
        guard !layout.pages.isEmpty else { throw StoreError.noPages }
        let data = layout.fileData()
        let changed: Current? = try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            seen = stamp()
            return replace(with: Current(data: data, tag: Self.tag(for: data), isCustom: true, problem: nil))
        }
        if let changed { onChange?(changed) }
    }

    /// Goes back to the built-in screens by removing the user's file.
    public func reset() throws {
        let changed: Current? = try lock.withLock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            seen = nil
            return replace(with: Self.fallback(builtIn(), problem: nil))
        }
        if let changed { onChange?(changed) }
    }

    /// Reads the file again if it changed since the last look. Returns whether the layout changed.
    @discardableResult
    public func reload() -> Bool {
        let changed: Current? = lock.withLock {
            guard let stamp = stamp() else {
                // No file of the user's: the built-in screens, which change while developing with a web root.
                seen = nil
                return replace(with: Self.fallback(builtIn(), problem: nil))
            }
            if stamp == seen { return nil }
            seen = stamp
            guard let data = try? Data(contentsOf: url) else {
                return replace(with: Self.fallback(builtIn(), problem: "PadDeck can't open \(url.path)."))
            }
            if self.stamp() != stamp {
                // Changed while being read: look again next time.
                seen = nil
                return nil
            }
            do {
                let layout = try PanelLayout(data: data)
                guard !layout.pages.isEmpty else { throw StoreError.noPages }
                return replace(with: Current(data: data, tag: Self.tag(for: data), isCustom: true, problem: nil))
            } catch {
                if let modified = stamp[.modificationDate] as? Date, Date().timeIntervalSince(modified) < writeGrace {
                    seen = nil
                    return nil
                }
                let reason = (error as? StoreError)?.description ?? Self.describe(error)
                return replace(with: Self.fallback(builtIn(), problem:
                    "\(url.path) couldn't be read (\(reason)), so the iPad shows the built-in screens."))
            }
        }
        if let changed { onChange?(changed) }
        return changed != nil
    }

    /// Looks for changes to the file every `interval` seconds.
    public func startWatching(every interval: TimeInterval = 1, queue: DispatchQueue) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.reload() }
        lock.withLock {
            self.timer?.cancel()
            self.timer = timer
        }
        timer.resume()
    }

    public func stopWatching() {
        lock.withLock {
            timer?.cancel()
            timer = nil
        }
    }

    enum StoreError: Error, CustomStringConvertible {
        case noPages

        var description: String { "it has no pages" }
    }

    // MARK: Helpers (called with the lock held)

    /// Sets the current layout; returns it if it differs from before.
    private func replace(with new: Current) -> Current? {
        guard new != _current else { return nil }
        _current = new
        return new
    }

    private func stamp() -> [FileAttributeKey: AnyHashable]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        var stamp: [FileAttributeKey: AnyHashable] = [:]
        for key in [FileAttributeKey.modificationDate, .size, .systemFileNumber] {
            if let value = attributes[key] as? AnyHashable { stamp[key] = value }
        }
        return stamp
    }

    private static func fallback(_ data: Data?, problem: String?) -> Current {
        let data = data ?? Data(#"{"version": 1, "pages": [{"name": "Home", "widgets": []}]}"#.utf8)
        return Current(data: data, tag: tag(for: data), isCustom: false, problem: problem)
    }

    /// Same form as the ETags of the panel's other files.
    static func tag(for data: Data) -> String {
        "\"" + SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() + "\""
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let context), DecodingError.typeMismatch(_, let context),
             DecodingError.valueNotFound(_, let context), DecodingError.keyNotFound(_, let context):
            let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            return path.isEmpty ? context.debugDescription : "\(path.drop { $0 == "." }): \(context.debugDescription)"
        default:
            return error.localizedDescription
        }
    }
}
