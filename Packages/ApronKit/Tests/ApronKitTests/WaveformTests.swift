import XCTest
@testable import ApronKit

/// apron-web's `waveform.test.ts`, with its literal values.
final class WaveformTests: XCTestCase {
    private func rounded(_ values: [Double], _ places: Double) -> [Double] {
        values.map { ($0 * places).rounded() / places }
    }

    func testGivesEachSliceItsLoudnessTheLoudestScaledToOne() {
        XCTAssertEqual(Waveform.bucketPeaks([0.5, -0.5, 0.25, -0.25, 0, 0], bars: 3), [1, 0.5, 0])
    }

    func testSpreadsUnevenSlicesOverTheClipAndGivesSilenceAllZeros() {
        XCTAssertEqual(rounded(Waveform.bucketPeaks(Array(repeating: 0.1, count: 10), bars: 4), 100), [1, 1, 1, 1])
        XCTAssertEqual(Waveform.bucketPeaks(Array(repeating: 0, count: 8), bars: 4), [0, 0, 0, 0])
    }

    func testBucketsFedInChunksGiveWhatTheWholeClipGives() {
        let samples: [Float] = (0 ..< 1000).map { Float(sin(Double($0) / 37)) * Float($0 % 7) / 7 }
        var buckets = Waveform.Buckets(frames: samples.count, bars: 13)
        for start in stride(from: 0, to: samples.count, by: 97) {
            samples[start ..< min(start + 97, samples.count)].withUnsafeBufferPointer { buckets.add($0) }
        }
        XCTAssertEqual(buckets.peaks, Waveform.bucketPeaks(samples, bars: 13))
    }

    func testFoldsSlicesIntoFewerBarsByTheirCombinedLoudness() {
        XCTAssertEqual(Waveform.resample([1, 1, 0.5, 0.5], bars: 2), [1, 0.5])
        XCTAssertEqual(rounded(Waveform.resample([0, 0, 0.6, 0.8], bars: 2), 1000), [0, 1])
    }

    func testSpreadsSlicesThatDontDivideEvenlyAndKeepsThemForAsManyBarsOrMore() {
        XCTAssertEqual(Waveform.resample([1, 0, 0, 0, 1], bars: 2).count, 2)
        XCTAssertEqual(Waveform.resample([0.2, 1], bars: 2), [0.2, 1])
        XCTAssertEqual(Waveform.resample([0.2, 1], bars: 5), [0.2, 1])
    }

    func testDrawsAsManyBarsAsTheWidthHasRoomForAtLeast24AndAtMost160() {
        XCTAssertEqual(Waveform.bars(forWidth: 279), 93)
        XCTAssertEqual(Waveform.bars(forWidth: 30), 24)
        XCTAssertEqual(Waveform.bars(forWidth: 900), 160)
    }

    func testTheQuietestBarIsStillADot() {
        XCTAssertEqual(Waveform.halfHeight(1), 0.9, accuracy: 1e-9)
        XCTAssertEqual(Waveform.halfHeight(0), 0.08, accuracy: 1e-9)
    }

    func testClockReadsMinutesAndSecondsAndHoursPastAnHour() {
        XCTAssertEqual(Waveform.clock(0), "0:00")
        XCTAssertEqual(Waveform.clock(65.9), "1:05")
        XCTAssertEqual(Waveform.clock(3725), "1:02:05")
        XCTAssertEqual(Waveform.clock(.nan), "0:00")
    }
}
