import PadDeckKit
import SwiftUI

/// A Stream Deck-style button.
struct DeckButtonWidget: View {
    let button: DeckButton
    let size: CGSize
    @EnvironmentObject private var model: AppModel
    @State private var feedback: Bool?

    var body: some View {
        Button {
            model.perform(button.action) { result in
                withAnimation(.easeOut(duration: 0.15)) { feedback = result.ok }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    withAnimation(.easeOut(duration: 0.3)) { feedback = nil }
                }
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(gradient: Gradient(colors: [button.color.color, button.color.color.opacity(0.72)]),
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12))
                VStack(spacing: size.height * 0.07) {
                    Image(systemName: feedback == nil ? button.symbol : feedback! ? "checkmark" : "xmark")
                        .font(.system(size: min(size.width, size.height) * 0.28, weight: .semibold))
                        .frame(height: min(size.width, size.height) * 0.34)
                    if size.height > 90 {
                        Text(button.title)
                            .font(.system(size: min(17, size.height * 0.12), weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .foregroundColor(.white)
                .padding(10)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(button.title)
        .accessibilityHint(button.action.summary)
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// The Mac's output volume, with mute and microphone toggles.
struct VolumeWidget: View {
    let size: CGSize
    @EnvironmentObject private var media: LiveMedia
    @EnvironmentObject private var model: AppModel
    @State private var dragLevel: Double?
    @State private var lastSent = Date.distantPast

    var body: some View {
        let audio = media.audio
        let level = dragLevel ?? audio?.outputVolume ?? 0
        let muted = audio?.outputMuted ?? false
        Card(padding: 12) {
            HStack(spacing: 14) {
                Button {
                    model.perform(.volume(command: .toggleMute))
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : level < 0.33 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(muted ? Theme.bad : Theme.media)
                        .frame(width: 34)
                }
                .buttonStyle(PressableStyle())

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1))
                        Capsule().fill(muted ? Color.white.opacity(0.3) : Theme.media)
                            .frame(width: max(18, geometry.size.width * CGFloat(level)))
                    }
                    .frame(height: 18)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let newLevel = min(max(Double(value.location.x / geometry.size.width), 0), 1)
                            dragLevel = newLevel
                            if Date().timeIntervalSince(lastSent) > 0.08 {
                                lastSent = Date()
                                model.perform(.volume(command: .set(level: newLevel)))
                            }
                        }
                        .onEnded { _ in
                            if let dragLevel { model.perform(.volume(command: .set(level: dragLevel))) }
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 600_000_000)
                                dragLevel = nil
                            }
                        })
                }
                .disabled(audio?.outputVolume == nil)

                Text(audio?.outputVolume == nil ? "–" : "\(Format.percent(level))")
                    .font(Theme.number(18))
                    .frame(width: 40, alignment: .trailing)

                if size.width > 320, let micMuted = audio?.inputMuted {
                    Button {
                        model.perform(.toggleMicMute)
                    } label: {
                        Image(systemName: micMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(micMuted ? Theme.bad : Theme.good)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

struct NowPlayingWidget: View {
    let size: CGSize
    @EnvironmentObject private var media: LiveMedia
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Card {
            if let track = media.nowPlaying {
                HStack(spacing: 16) {
                    artwork(for: track)
                        .frame(width: max(0, size.height - 28), height: max(0, size.height - 28))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(track.player.uppercased())
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .kerning(0.6)
                            .foregroundColor(Theme.media)
                        Text(track.title)
                            .font(.system(size: min(24, size.height * 0.13), weight: .bold))
                            .lineLimit(2)
                        if let artist = track.artist, !artist.isEmpty {
                            Text(artist).font(.system(size: 15, weight: .medium)).foregroundColor(Theme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        TrackProgress(track: track)
                        HStack(spacing: 26) {
                            control("backward.fill", .previous)
                            control(track.isPlaying ? "pause.fill" : "play.fill", .playPause, large: true)
                            control("forward.fill", .next)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    WidgetHeader(title: "Now Playing", symbol: "music.note", tint: Theme.media)
                    Spacer()
                    HStack(spacing: 12) {
                        Image(systemName: "music.note.list").font(.system(size: 30)).foregroundColor(Theme.tertiary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Nothing playing").font(.system(size: 17, weight: .semibold))
                            Text(model.welcome?.capabilities.media == false ? "Media is turned off on the Mac."
                                 : "Play something in Music or Spotify.")
                                .font(.system(size: 13))
                                .foregroundColor(Theme.secondary)
                        }
                    }
                    Spacer()
                    HStack(spacing: 26) {
                        control("backward.fill", .previous)
                        control("playpause.fill", .playPause, large: true)
                        control("forward.fill", .next)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func artwork(for track: NowPlaying) -> some View {
        if let image = media.artwork {
            Image(uiImage: image).resizable().scaledToFill()
        } else if let url = track.artworkURL.flatMap(URL.init(string:)) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                artworkPlaceholder
            }
        } else {
            artworkPlaceholder
        }
    }

    private var artworkPlaceholder: some View {
        ZStack {
            LinearGradient(gradient: Gradient(colors: [Theme.media.opacity(0.5), Theme.memory.opacity(0.4)]),
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note").font(.system(size: 36, weight: .semibold)).foregroundColor(.white.opacity(0.8))
        }
    }

    private func control(_ symbol: String, _ command: MediaCommand, large: Bool = false) -> some View {
        Button {
            model.perform(.media(command: command))
        } label: {
            Image(systemName: symbol)
                .font(.system(size: large ? 26 : 20, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: large ? 54 : 40, height: large ? 54 : 40)
                .background(Circle().fill(Color.white.opacity(large ? 0.14 : 0.06)))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Position within the track, moving on between samples while it plays.
struct TrackProgress: View {
    let track: NowPlaying

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let duration = track.duration ?? 0
            let elapsed = min(duration, (track.elapsed ?? 0)
                + (track.isPlaying ? context.date.timeIntervalSince(track.sampledAt) : 0))
            VStack(spacing: 4) {
                BarMeter(value: duration > 0 ? elapsed / duration : 0, color: Theme.media, height: 5)
                HStack {
                    Text(Format.clock(elapsed))
                    Spacer()
                    Text(duration > 0 ? "-" + Format.clock(duration - elapsed) : "")
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(Theme.tertiary)
            }
        }
    }
}
