import AppKit
import Foundation
import ImageIO
import PadDeckKit
import UniformTypeIdentifiers

/// Reads and controls Music and Spotify through AppleScript.
///
/// macOS 15.4 closed the private MediaRemote framework to other apps, so this covers the two players that offer
/// scripting. The first query asks the user for the Automation permission. Use on the main thread only.
@MainActor
final class MediaMonitor {
    struct Player: Sendable {
        let name: String
        let bundleID: String
    }

    static let spotify = Player(name: "Spotify", bundleID: "com.spotify.client")
    static let music = Player(name: "Music", bundleID: "com.apple.Music")

    private var scripts: [String: NSAppleScript] = [:]
    /// Players the user refused Automation access to; not asked again this run.
    private var denied: Set<String> = []
    private var artworkCache: (id: String, data: Data?)?
    private var lastPlayer: Player?

    nonisolated init() {}

    /// The playing track, or the paused one if nothing plays. Nil when neither player runs or has a track.
    func sample() -> NowPlaying? {
        var paused: NowPlaying?
        for player in [Self.spotify, Self.music] where isRunning(player) && !denied.contains(player.bundleID) {
            guard let state = query(player) else { continue }
            if state.isPlaying {
                lastPlayer = player
                return withArtwork(state, player: player)
            }
            if paused == nil {
                paused = state
                lastPlayer = player
            }
        }
        guard let paused, let player = lastPlayer else { return nil }
        return withArtwork(paused, player: player)
    }

    /// Sends a command to the last active player. False when no scriptable player runs.
    func control(_ command: MediaCommand) -> Bool {
        let player = lastPlayer.flatMap { isRunning($0) ? $0 : nil }
            ?? [Self.spotify, Self.music].first(where: isRunning)
        guard let player else { return false }
        let verb = switch command {
        case .playPause: "playpause"
        case .next: "next track"
        case .previous: "previous track"
        }
        return run("tell application id \"\(player.bundleID)\" to \(verb)", key: "\(player.bundleID).\(verb)", player: player) != nil
    }

    private func isRunning(_ player: Player) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
    }

    private func query(_ player: Player) -> NowPlaying? {
        let source: String
        if player.bundleID == Self.spotify.bundleID {
            source = """
            tell application id "\(player.bundleID)"
                if player state is stopped then return {"stopped"}
                set t to current track
                return {player state as text, name of t, artist of t, album of t, duration of t, player position, artwork url of t, id of t}
            end tell
            """
        } else {
            source = """
            tell application id "\(player.bundleID)"
                if player state is stopped then return {"stopped"}
                set t to current track
                return {player state as text, name of t, artist of t, album of t, duration of t, player position, "", persistent ID of t}
            end tell
            """
        }
        guard let list = run(source, key: "\(player.bundleID).query", player: player), list.numberOfItems >= 8,
              let state = list.atIndex(1)?.stringValue, state != "stopped",
              let title = list.atIndex(2)?.stringValue, !title.isEmpty else { return nil }
        // Spotify reports the duration in milliseconds, Music in seconds.
        var duration = list.atIndex(5)?.doubleValue
        if player.bundleID == Self.spotify.bundleID { duration = duration.map { $0 / 1000 } }
        let artworkURL = list.atIndex(7)?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        return NowPlaying(
            player: player.name, playerBundleID: player.bundleID, title: title,
            artist: list.atIndex(3)?.stringValue, album: list.atIndex(4)?.stringValue,
            duration: duration, elapsed: list.atIndex(6)?.doubleValue,
            isPlaying: state == "playing", artworkID: list.atIndex(8)?.stringValue,
            artworkURL: artworkURL, artwork: nil, sampledAt: Date())
    }

    /// Adds Music's artwork as a small JPEG, fetched once per track.
    private func withArtwork(_ state: NowPlaying, player: Player) -> NowPlaying {
        guard player.bundleID == Self.music.bundleID, let id = state.artworkID else { return state }
        var copy = state
        if artworkCache?.id != id {
            let raw = run("tell application id \"\(player.bundleID)\" to get raw data of artwork 1 of current track",
                          key: "music.artwork", player: player)?.data
            artworkCache = (id, raw.flatMap { Self.jpeg(from: $0, maxPixels: 360) })
        }
        copy.artwork = artworkCache?.data
        if copy.artwork == nil { copy.artworkID = nil }
        return copy
    }

    private func run(_ source: String, key: String, player: Player) -> NSAppleEventDescriptor? {
        let script = scripts[key] ?? NSAppleScript(source: source)
        scripts[key] = script
        var error: NSDictionary?
        let result = script?.executeAndReturnError(&error)
        if let error, error[NSAppleScript.errorNumber] as? Int == -1743 {
            // errAEEventNotPermitted: the user said no to Automation for this player.
            denied.insert(player.bundleID)
        }
        return error == nil ? result : nil
    }

    static func jpeg(from data: Data, maxPixels: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
