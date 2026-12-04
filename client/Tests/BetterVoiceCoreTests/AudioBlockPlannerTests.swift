import XCTest
@testable import BetterVoiceCore

final class AudioBlockPlannerTests: XCTestCase {
    private let rate = 16_000

    /// Loud "speech" everywhere except the given quiet intervals (seconds).
    private func audio(seconds: Double, quiet: [ClosedRange<Double>]) -> [Float] {
        var samples = [Float](repeating: 0, count: Int(seconds * Double(rate)))
        for i in 0..<samples.count {
            let t = Double(i) / Double(rate)
            let isQuiet = quiet.contains { $0.contains(t) }
            samples[i] = isQuiet ? 0.0005 * Float(sin(Double(i) * 0.3)) : 0.2 * Float(sin(Double(i) * 0.05 + Double(i % 7)))
        }
        return samples
    }

    func testEmptyAudioHasNoBlocks() {
        XCTAssertTrue(AudioBlockPlanner.plan(samples: [], sampleRate: rate).isEmpty)
    }

    func testShortFileIsOneBlock() {
        let samples = audio(seconds: 20, quiet: [])
        XCTAssertEqual(AudioBlockPlanner.plan(samples: samples, sampleRate: rate), [0..<samples.count])
    }

    func testFileJustOverTargetButWithinTailAllowanceIsStillOneBlock() {
        let samples = audio(seconds: 340, quiet: [])
        XCTAssertEqual(AudioBlockPlanner.plan(samples: samples, sampleRate: rate).count, 1)
    }

    func testBlocksAreContiguousCoverEverythingAndLandOnTheQuietPoints() {
        // 12 minutes; pauses 8 s away from the 300 s and 600 s targets (inside the 20 s search).
        let samples = audio(seconds: 720, quiet: [307.5...308.5, 591.0...592.0])
        let blocks = AudioBlockPlanner.plan(samples: samples, sampleRate: rate)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.first?.lowerBound, 0)
        XCTAssertEqual(blocks.last?.upperBound, samples.count)
        for (a, b) in zip(blocks, blocks.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
        let cut1 = Double(blocks[0].upperBound) / Double(rate)
        let cut2 = Double(blocks[1].upperBound) / Double(rate)
        XCTAssertTrue((307.5...308.5).contains(cut1), "cut at \(cut1)")
        XCTAssertTrue((591.0...592.0).contains(cut2), "cut at \(cut2)")
    }

    func testNoBlockIsShorterThanHalfTheTargetExceptNever() {
        let samples = audio(seconds: 1000, quiet: [])
        let blocks = AudioBlockPlanner.plan(samples: samples, sampleRate: rate)
        for block in blocks { XCTAssertGreaterThanOrEqual(block.count, 60 * rate) }
        XCTAssertEqual(blocks.reduce(0) { $0 + $1.count }, samples.count)
    }

    func testTailShorterThanMinimumIsFoldedIntoThePreviousBlock() {
        let samples = audio(seconds: 330, quiet: [])
        XCTAssertEqual(AudioBlockPlanner.plan(samples: samples, sampleRate: rate).count, 1)
    }

    func testDigitalSilenceTiesGoToTheCutNearestTheTarget() {
        var samples = audio(seconds: 700, quiet: [])
        for i in (290 * rate)..<(330 * rate) { samples[i] = 0 }
        let blocks = AudioBlockPlanner.plan(samples: samples, sampleRate: rate)
        let cut = Double(blocks[0].upperBound) / Double(rate)
        XCTAssertEqual(cut, 300, accuracy: 0.5)
    }

    // MARK: voicedSpan

    func testVoicedSpanTrimsLeadingAndTrailingSilence() {
        let samples = audio(seconds: 10, quiet: [0...2.0, 7.0...10.0])
        let span = AudioBlockPlanner.voicedSpan(in: samples, range: 0..<samples.count, sampleRate: rate, padSeconds: 0.1)
        XCTAssertNotNil(span)
        XCTAssertEqual(span!.lowerBound, 1.9, accuracy: 0.1)
        XCTAssertEqual(span!.upperBound, 7.1, accuracy: 0.1)
    }

    func testVoicedSpanOfPureSilenceIsNil() {
        let samples = [Float](repeating: 0, count: 5 * rate)
        XCTAssertNil(AudioBlockPlanner.voicedSpan(in: samples, range: 0..<samples.count, sampleRate: rate))
    }

    func testVoicedSpanIsRelativeToTheStartOfTheSamplesNotTheRange() {
        let samples = audio(seconds: 20, quiet: [0...12.0, 16.0...20.0])
        let span = AudioBlockPlanner.voicedSpan(in: samples, range: (10 * rate)..<(20 * rate), sampleRate: rate, padSeconds: 0)
        XCTAssertEqual(span!.lowerBound, 12.0, accuracy: 0.1)
        XCTAssertEqual(span!.upperBound, 16.0, accuracy: 0.1)
    }

    // MARK: silence

    func testDigitalSilenceDetection() {
        var samples = audio(seconds: 4, quiet: [])
        for i in (2 * rate)..<(4 * rate) { samples[i] = 0 }
        XCTAssertTrue(AudioBlockPlanner.isDigitalSilence(in: samples, range: (2 * rate)..<(4 * rate)))
        XCTAssertFalse(AudioBlockPlanner.isDigitalSilence(in: samples, range: 0..<(4 * rate)))
        // A quiet room (about -50 dBFS) is not digital silence.
        let hiss = [Float](repeating: 0.003, count: rate)
        XCTAssertFalse(AudioBlockPlanner.isDigitalSilence(in: hiss, range: 0..<rate))
    }
}
