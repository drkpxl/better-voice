import XCTest
@testable import BetterVoiceCore

final class VoiceFeedResamplerTests: XCTestCase {

    private func resample(_ input: [Float], rate: Double, chunk: Int? = nil) -> [Float] {
        var r = VoiceFeedResampler()
        var out: [Float] = []
        let step = chunk ?? input.count
        var i = 0
        while i < input.count {
            let n = min(step, input.count - i)
            var scratch = [Float](repeating: 0, count: VoiceFeedResampler.maxOutputCount(frames: n, sampleRate: rate))
            let written = input.withUnsafeBufferPointer { src in
                scratch.withUnsafeMutableBufferPointer { dst in
                    r.process(frames: n, sampleRate: rate, output: dst.baseAddress!, outputCapacity: dst.count) { src[i + $0] }
                }
            }
            out += scratch[0..<written]
            i += n
        }
        return out
    }

    func test_outputLengthMatchesRatio() {
        for rate in [48_000.0, 44_100.0, 32_000.0, 24_000.0, 16_000.0, 8_000.0] {
            let seconds = 2.0
            let input = [Float](repeating: 0.25, count: Int(rate * seconds))
            let out = resample(input, rate: rate)
            XCTAssertEqual(Double(out.count), 16_000 * seconds, accuracy: 3, "rate \(rate)")
        }
    }

    func test_constantSignalIsPreserved() {
        for rate in [48_000.0, 44_100.0, 16_000.0, 8_000.0] {
            let out = resample([Float](repeating: 0.5, count: Int(rate)), rate: rate)
            XCTAssertFalse(out.isEmpty)
            // Ignore the last sample, which can be a partial slot.
            for s in out.dropLast() { XCTAssertEqual(s, 0.5, accuracy: 1e-4, "rate \(rate)") }
        }
    }

    func test_chunkingDoesNotChangeTheResult() {
        let rate = 44_100.0
        let input = (0..<44_100).map { Float(sin(Double($0) * 0.05)) }
        let whole = resample(input, rate: rate)
        let pieces = resample(input, rate: rate, chunk: 441)
        let odd = resample(input, rate: rate, chunk: 997)
        XCTAssertEqual(whole.count, pieces.count)
        XCTAssertEqual(whole.count, odd.count)
        for i in 0..<whole.count {
            XCTAssertEqual(whole[i], pieces[i], accuracy: 1e-5)
            XCTAssertEqual(whole[i], odd[i], accuracy: 1e-5)
        }
    }

    func test_lowToneSurvivesAndHighToneIsAttenuated() {
        let rate = 48_000.0
        func rms(_ x: [Float]) -> Double { (x.map { Double($0 * $0) }.reduce(0, +) / Double(x.count)).squareRoot() }
        let low = (0..<48_000).map { Float(sin(2 * .pi * 500 * Double($0) / rate)) }     // speech band
        let high = (0..<48_000).map { Float(sin(2 * .pi * 15_000 * Double($0) / rate)) } // would alias
        XCTAssertGreaterThan(rms(resample(low, rate: rate)), 0.65)
        XCTAssertLessThan(rms(resample(high, rate: rate)), 0.35)
    }

    func test_outputCapacityNeverOverrun() {
        var r = VoiceFeedResampler()
        let input = [Float](repeating: 1, count: 4800)
        var out = [Float](repeating: -1, count: 10)
        let written = out.withUnsafeMutableBufferPointer { dst in
            input.withUnsafeBufferPointer { src in
                r.process(frames: 4800, sampleRate: 48_000, output: dst.baseAddress!, outputCapacity: 10) { src[$0] }
            }
        }
        XCTAssertEqual(written, 10)
    }

    func test_rateChangeMidStreamResetsInsteadOfCorrupting() {
        var r = VoiceFeedResampler()
        var out = [Float](repeating: 0, count: 5000)
        let ones = [Float](repeating: 1, count: 4800)
        var total = 0
        total += out.withUnsafeMutableBufferPointer { dst in
            ones.withUnsafeBufferPointer { src in
                r.process(frames: 4800, sampleRate: 48_000, output: dst.baseAddress!, outputCapacity: 5000) { src[$0] }
            }
        }
        total += out.withUnsafeMutableBufferPointer { dst in
            ones.withUnsafeBufferPointer { src in
                r.process(frames: 1600, sampleRate: 16_000, output: dst.baseAddress!, outputCapacity: 5000) { src[$0] }
            }
        }
        XCTAssertEqual(total, 1600 + 1600, accuracy: 3)
    }

    // MARK: - Ring

    func test_ringRoundTrip() {
        var ring = VoiceSampleRing(capacity: 8)
        let a: [Float] = [1, 2, 3, 4, 5]
        a.withUnsafeBufferPointer { ring.append($0) }
        var out = [Float](repeating: 0, count: 3)
        XCTAssertTrue(ring.drain(3, into: &out))
        XCTAssertEqual(out, [1, 2, 3])
        XCTAssertEqual(ring.availableCount, 2)
        XCTAssertFalse(ring.drain(3, into: &out), "not enough samples: must not move anything")
        XCTAssertEqual(ring.availableCount, 2)
    }

    func test_ringWrapsAroundCorrectly() {
        var ring = VoiceSampleRing(capacity: 8)
        var out = [Float](repeating: 0, count: 6)
        let a: [Float] = [1, 2, 3, 4, 5, 6]
        a.withUnsafeBufferPointer { ring.append($0) }
        XCTAssertTrue(ring.drain(6, into: &out))
        let b: [Float] = [7, 8, 9, 10, 11, 12]
        b.withUnsafeBufferPointer { ring.append($0) }       // wraps the end of storage
        XCTAssertTrue(ring.drain(6, into: &out))
        XCTAssertEqual(out, b)
    }

    func test_ringDropsOldestWhenFull() {
        var ring = VoiceSampleRing(capacity: 4)
        let a: [Float] = [1, 2, 3, 4, 5, 6]
        a.withUnsafeBufferPointer { ring.append($0) }
        var out = [Float](repeating: 0, count: 4)
        XCTAssertTrue(ring.drain(4, into: &out))
        XCTAssertEqual(out, [3, 4, 5, 6])
        XCTAssertEqual(ring.droppedSamples, 2)

        let b: [Float] = [1, 2, 3]
        b.withUnsafeBufferPointer { ring.append($0) }
        let c: [Float] = [4, 5]
        c.withUnsafeBufferPointer { ring.append($0) }       // overflows by one
        XCTAssertTrue(ring.drain(4, into: &out))
        XCTAssertEqual(out, [2, 3, 4, 5])
        XCTAssertEqual(ring.droppedSamples, 3)
    }
}
