import Foundation

/// An audio clip's waveform, as apron-web's `waveform.ts` (#237, #241): the clip reduced to
/// `resolution` slices, each as loud as its RMS, the loudest 1, then drawn in as many bars as
/// the player's width has room for (`resample`). Decoding is the app's; this is the arithmetic.
public enum Waveform {
    /// The slices a clip is decoded into: as many bars as the widest player draws.
    public static let resolution = 160
    /// Larger than this isn't decoded for a picture of it: a voice note is a few hundred KB.
    public static let maxBytes = 4 * 1024 * 1024
    /// Longer than this (ten minutes) keeps the plain bar.
    public static let maxSeconds: Double = 600
    /// A bar is 2 pt wide with a gap, so as many as fit at this pitch, and never fewer than `minBars`.
    public static let barPitch: Double = 3
    public static let minBars = 24

    /// How many bars a player `width` wide draws.
    public static func bars(forWidth width: Double) -> Int {
        max(minBars, min(resolution, Int((width / barPitch).rounded())))
    }

    /// How loud each of `bars` slices of `samples` is (RMS), scaled so the loudest is 1 (all 0
    /// for silence).
    public static func bucketPeaks(_ samples: [Float], bars: Int) -> [Double] {
        var buckets = Buckets(frames: samples.count, bars: bars)
        samples.withUnsafeBufferPointer { buckets.add($0) }
        return buckets.peaks
    }

    /// `peaks` in `bars` bars, each as loud as the slices it takes in together (the RMS of their
    /// RMS, as they are of equal length), scaled so the loudest is 1. As many bars as peaks, or
    /// more, gives the peaks.
    public static func resample(_ peaks: [Double], bars: Int) -> [Double] {
        let n = peaks.count
        guard bars < n else { return peaks }
        let levels = (0 ..< bars).map { bar in
            let start = bar * n / bars
            let end = max(start + 1, (bar + 1) * n / bars)
            let sum = peaks[start ..< end].reduce(0) { $0 + $1 * $1 }
            return (sum / Double(end - start)).squareRoot()
        }
        return normalized(levels)
    }

    /// A bar's half height, from the middle line, for a peak: quiet parts keep a dot's height.
    public static func halfHeight(_ peak: Double) -> Double { 0.08 + 0.82 * peak }

    /// The sum of squares of each slice, fed a clip's samples in order, a chunk at a time, so a
    /// decoder never holds the whole clip.
    public struct Buckets: Sendable {
        private var sums: [Double]
        private var counts: [Int]
        /// The frame each slice ends before.
        private let ends: [Int]
        private var frame = 0
        private var bar = 0

        public init(frames: Int, bars: Int) {
            let step = Double(frames) / Double(bars)
            sums = Array(repeating: 0, count: bars)
            counts = Array(repeating: 0, count: bars)
            ends = (0 ..< bars).map { Int((Double($0 + 1) * step).rounded(.down)) }
        }

        public mutating func add(_ samples: UnsafeBufferPointer<Float>) {
            for sample in samples {
                while bar < ends.count, frame >= ends[bar] { bar += 1 }
                guard bar < ends.count else { return }
                sums[bar] += Double(sample) * Double(sample)
                counts[bar] += 1
                frame += 1
            }
        }

        public var peaks: [Double] {
            Waveform.normalized(zip(sums, counts).map { sum, count in count > 0 ? (sum / Double(count)).squareRoot() : 0 })
        }
    }

    static func normalized(_ levels: [Double]) -> [Double] {
        let top = levels.max() ?? 0
        return top > 0 ? levels.map { $0 / top } : levels
    }

    /// `m:ss`, or `h:mm:ss` past an hour, as the web's player shows a time.
    public static func clock(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let h = whole / 3600, m = whole % 3600 / 60, s = whole % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
