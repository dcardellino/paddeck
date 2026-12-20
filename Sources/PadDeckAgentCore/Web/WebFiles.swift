import CryptoKit
import Foundation

/// The web panel's files: from the agent's resource bundle, or from a folder while developing.
final class WebFiles: @unchecked Sendable {
    struct File {
        let data: Data
        let contentType: String
        let etag: String
    }

    let directory: URL?
    /// Files from a development folder are read on every request.
    private let live: Bool
    private var cache: [String: File] = [:]

    init(root: URL?) {
        if let root {
            directory = root
            live = true
        } else {
            directory = Self.bundledDirectory()
            live = false
        }
    }

    func file(named name: String) -> File? {
        guard Self.isValidName(name), let directory else { return nil }
        if !live, let cached = cache[name] { return cached }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        let digest = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = File(data: data, contentType: Self.contentType(for: name), etag: "\"\(digest)\"")
        if !live { cache[name] = file }
        return file
    }

    /// Plain file names only: no folders, no hidden files.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.count < 64 && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    static func contentType(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "png": "image/png"
        case "svg": "image/svg+xml"
        case "json": "application/json"
        default: "application/octet-stream"
        }
    }

    static let bundleName = "PadDeck_PadDeckAgentCore.bundle"

    /// Looks for SwiftPM's resource bundle in an app's Resources folder and next to a command-line executable.
    static func bundledDirectory() -> URL? {
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent(bundleName)) }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent(bundleName))
        }
        // Next to the bundle holding this code, e.g. a test bundle in SwiftPM's build folder.
        candidates.append(Bundle(for: WebFiles.self).bundleURL.deletingLastPathComponent().appendingPathComponent(bundleName))
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let bundle = Bundle(url: url), let folder = bundle.url(forResource: "Static", withExtension: nil) {
                return folder
            }
            let flat = url.appendingPathComponent("Static")
            if FileManager.default.fileExists(atPath: flat.path) { return flat }
        }
        return nil
    }
}
