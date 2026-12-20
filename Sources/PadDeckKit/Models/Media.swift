import Foundation

/// What a media player on the Mac is playing.
public struct NowPlaying: Codable, Sendable, Equatable {
    /// Display name of the player, e.g. "Spotify".
    public var player: String
    public var playerBundleID: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var duration: TimeInterval?
    /// Position when the sample was taken; extrapolate with `sampledAt` while playing.
    public var elapsed: TimeInterval?
    public var isPlaying: Bool
    /// Changes whenever the artwork changes. `artwork` is sent only with the first message for a new id.
    public var artworkID: String?
    /// A remote artwork URL the iPad can load itself (Spotify).
    public var artworkURL: String?
    /// JPEG artwork (Music), sent once per `artworkID`.
    public var artwork: Data?
    public var sampledAt: Date

    public init(player: String, playerBundleID: String, title: String, artist: String?, album: String?,
                duration: TimeInterval?, elapsed: TimeInterval?, isPlaying: Bool, artworkID: String?,
                artworkURL: String?, artwork: Data?, sampledAt: Date) {
        self.player = player
        self.playerBundleID = playerBundleID
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.elapsed = elapsed
        self.isPlaying = isPlaying
        self.artworkID = artworkID
        self.artworkURL = artworkURL
        self.artwork = artwork
        self.sampledAt = sampledAt
    }

    /// The same track state without the artwork bytes, for comparing samples.
    public var withoutArtworkData: NowPlaying {
        var copy = self
        copy.artwork = nil
        return copy
    }
}

/// The Mac's default output and input devices.
public struct AudioState: Codable, Sendable, Equatable {
    public var outputDevice: String?
    /// 0...1, nil when the device has no software volume.
    public var outputVolume: Double?
    public var outputMuted: Bool
    public var inputDevice: String?
    public var inputMuted: Bool?

    public init(outputDevice: String?, outputVolume: Double?, outputMuted: Bool, inputDevice: String?,
                inputMuted: Bool?) {
        self.outputDevice = outputDevice
        self.outputVolume = outputVolume
        self.outputMuted = outputMuted
        self.inputDevice = inputDevice
        self.inputMuted = inputMuted
    }
}
