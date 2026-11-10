import ApronKit
import AVFoundation
import SwiftUI

/// apron-web's AudioPlayer (#235, #237, #241), in the design system's own controls: an accent
/// play or pause button, a bar to seek along that becomes the clip's waveform once decoded, the
/// time played and the clip's length, and a 1×, 1.5×, 2× speed button. Starting one clip pauses
/// any other. A clip on the draft (`local`) is decoded at once; one in a message on first Play,
/// as nothing of it is fetched before. A clip that can't be played says so and its controls are
/// off. The player itself is one `AVPlayer`, made on first Play.
struct AudioPlayer: View {
    let url: URL
    /// What the clip is, for its controls' labels.
    let label: String
    var local = false
    @State private var player: AVPlayer?
    @State private var rate: Float = 1
    @State private var wave: WaveShape?
    @State private var barWidth: CGFloat = 0

    private static let rates: [Float] = [1, 1.5, 2]

    var body: some View {
        SwiftUI.TimelineView(.animation(minimumInterval: 0.25, paused: player == nil)) { _ in
            let state = PlayState(player: player, wave: wave)
            HStack(spacing: Tokens.Space.s3) {
                Button(state.playing ? "Pause \(label)" : "Play \(label)", systemImage: state.playing ? "pause.fill" : "play.fill", action: toggle)
                    .labelStyle(.iconOnly)
                    .font(.footnote)
                    .foregroundStyle(Palette.onAccent)
                    .frame(width: Tokens.Control.lg, height: Tokens.Control.lg)
                    .background(Palette.accent, in: Circle())
                    .touchTarget()
                    .disabled(state.failed)
                    .opacity(state.failed ? Tokens.Opacity.dim : 1)
                bar(state)
                Text(state.shown)
                    .apText(.sm).monospacedDigit().foregroundStyle(Palette.inkMuted)
                    .fixedSize()
                Button { speed() } label: {
                    Text("\(rate.formatted())×")
                        .apText(.xs).monospacedDigit().foregroundStyle(Palette.inkMuted)
                        .frame(minWidth: Tokens.Control.lg, minHeight: Tokens.Control.sm)
                        .background(Palette.timeline, in: Capsule())
                        .overlay(Capsule().strokeBorder(Palette.line))
                        .touchTarget()
                }
                .buttonStyle(.plain)
                .disabled(state.failed)
                .opacity(state.failed ? Tokens.Opacity.dim : 1)
                .accessibilityLabel("Playback speed \(rate.formatted())×")
            }
        }
        .task(id: url) { if local { await draw() } }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    /// The plain bar, or the waveform once decoded, filled with the accent as far as played;
    /// a touch or drag seeks there once the length is known.
    private func bar(_ state: PlayState) -> some View {
        Canvas { context, size in
            let played = size.width * state.progress
            if let wave {
                let peaks = Waveform.resample(wave.peaks, bars: Waveform.bars(forWidth: size.width))
                let pitch = size.width / CGFloat(max(peaks.count, 1))
                for (index, peak) in peaks.enumerated() {
                    let x = pitch * (CGFloat(index) + 0.5)
                    let half = size.height / 2 * Waveform.halfHeight(peak)
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: size.height / 2 - half))
                    line.addLine(to: CGPoint(x: x, y: size.height / 2 + half))
                    context.stroke(line, with: .color(x <= played ? Palette.accent : Palette.lineStrong),
                                   style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
            } else {
                let track = CGRect(x: 0, y: size.height / 2 - 2, width: size.width, height: 4)
                context.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(Palette.lineStrong))
                context.fill(Path(roundedRect: CGRect(x: 0, y: track.minY, width: played, height: 4), cornerRadius: 2), with: .color(Palette.accent))
            }
        }
        .frame(height: Tokens.Control.md)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            guard state.seekable, barWidth > 0 else { return }
            seek(to: state.duration * min(1, max(0, drag.location.x / barWidth)))
        })
        .accessibilityElement()
        .accessibilityLabel("Seek \(label)")
        .accessibilityValue(state.shown)
        .accessibilityAdjustableAction { direction in
            guard state.seekable else { return }
            seek(to: min(state.duration, max(0, state.time + (direction == .increment ? 5 : -5))))
        }
    }

    private func toggle() {
        let player = player ?? AVPlayer(url: url)
        if self.player == nil {
            self.player = player
            Task { await draw() }
        }
        if player.timeControlStatus != .paused {
            player.pause()
            return
        }
        if let other = NowPlaying.player, other !== player { other.pause() }
        NowPlaying.player = player
        let state = PlayState(player: player, wave: wave)
        if state.seekable, state.time >= state.duration - 0.05 { player.seek(to: .zero) }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        player.defaultRate = rate
        player.playImmediately(atRate: rate)
    }

    private func seek(to seconds: Double) {
        let player = player ?? AVPlayer(url: url)
        self.player = player
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func speed() {
        rate = Self.rates[((Self.rates.firstIndex(of: rate) ?? 0) + 1) % Self.rates.count]
        player?.defaultRate = rate
        if let player, player.timeControlStatus != .paused { player.rate = rate }
    }

    private func draw() async {
        guard wave == nil else { return }
        wave = await Waves.shape(of: url)
    }
}

/// What the player shows at a moment, read off the `AVPlayer`.
private struct PlayState {
    var playing = false
    var failed = false
    var time: Double = 0
    var duration: Double = .nan

    init(player: AVPlayer?, wave: WaveShape?) {
        let item = player?.currentItem
        playing = player.map { $0.timeControlStatus != .paused } ?? false
        failed = item?.status == .failed
        time = player?.currentTime().seconds ?? 0
        let reported = item?.duration.seconds ?? .nan
        duration = reported.isFinite && reported > 0 ? reported : wave?.duration ?? .nan
    }

    var seekable: Bool { duration.isFinite && duration > 0 && !failed }
    var progress: CGFloat { seekable ? CGFloat(min(1, max(0, time / duration))) : 0 }

    var shown: String {
        if failed { return "Can't play" }
        return seekable ? "\(Waveform.clock(time)) / \(Waveform.clock(duration))" : Waveform.clock(time)
    }
}

/// The clip playing now, anywhere in the app: starting another pauses it.
@MainActor
private enum NowPlaying {
    static weak var player: AVPlayer?
}

/// A clip's waveform and the length decoding found.
struct WaveShape: Sendable {
    var peaks: [Double]
    var duration: Double
}

/// Waves worked out (or being), by URL: a clip scrolled away and back isn't fetched again. One
/// too large or too long is remembered as such; one that failed is tried again next time.
@MainActor
enum Waves {
    private static var known: [URL: Task<WaveShape??, Never>] = [:]

    static func shape(of url: URL) async -> WaveShape? {
        if let task = known[url] { return await task.value ?? nil }
        let task = Task<WaveShape??, Never> {
            do {
                let file: URL
                if url.isFileURL {
                    file = url
                } else {
                    guard let data = try await MediaLoader.shared.data(url, upTo: Waveform.maxBytes) else { return .some(nil) }
                    file = URL.temporaryDirectory.appending(path: "wave-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "m4a" : url.pathExtension)")
                    try data.write(to: file)
                }
                defer { if !url.isFileURL { try? FileManager.default.removeItem(at: file) } }
                return .some(try await decode(file))
            } catch {
                return nil
            }
        }
        known[url] = task
        if known.count > 100, let first = known.keys.first(where: { $0 != url }) { known[first] = nil }
        let result = await task.value
        if result == nil { known[url] = nil }
        return result ?? nil
    }

    /// The clip in `Waveform.resolution` slices, read a chunk at a time off the main actor; nil
    /// for a clip longer than `Waveform.maxSeconds` or a file on disk larger than `Waveform.maxBytes`.
    @concurrent
    private static func decode(_ file: URL) async throws -> WaveShape? {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Waveform.maxBytes else { return nil }
        let audio = try AVAudioFile(forReading: file)
        let rate = audio.processingFormat.sampleRate
        let frames = Int(audio.length)
        let duration = Double(frames) / rate
        guard frames > 0, duration <= Waveform.maxSeconds,
              let chunk = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384) else { return nil }
        var buckets = Waveform.Buckets(frames: frames, bars: Waveform.resolution)
        while audio.framePosition < audio.length {
            try audio.read(into: chunk)
            guard chunk.frameLength > 0, let channel = chunk.floatChannelData?[0] else { break }
            buckets.add(UnsafeBufferPointer(start: channel, count: Int(chunk.frameLength)))
        }
        return WaveShape(peaks: buckets.peaks, duration: duration)
    }
}
