import Accelerate
import Dispatch
import Foundation

/// ITU-R BS.1770-4 loudness and true peak.
public final class LoudnessMeter {
    private static let stepSeconds = 0.1
    private static let stepsPerBlock = 4
    private static let absoluteGate = -70.0
    private static let relativeGate = -10.0
    private static let loudnessOffset = -0.691
    private static let surroundWeight = 1.41
    private static let lowFrequencyChannel = 3
    private static let biquadSections = 2

    private final class ChannelWork: @unchecked Sendable {
        var delay: [Double]
        var history: [Float]
        var floatScratch: [Float] = []
        var convScratch: [Float] = []
        var doubleScratch: [Double] = []
        var filtered: [Double] = []
        var peak: Float = 0

        init(delayCount: Int, historyCount: Int) {
            delay = [Double](repeating: 0, count: delayCount)
            history = [Float](repeating: 0, count: historyCount)
        }
    }

    private let channels: Int
    private let weights: [Double]
    private let stepFrames: Int
    private let setup: vDSP_biquad_SetupD
    private let channelWork: [ChannelWork]
    private let peak = TruePeakDetector()
    private var stepPower = 0.0
    private var stepFill = 0
    private var stepPowers: [Double] = []
    private var truePeakLinear = 0.0

    public init(sampleRate: Double, channels: Int) throws {
        try AudioMetadata.validate(sampleRate: sampleRate, channels: channels)
        guard
            let setup = vDSP_biquad_CreateSetupD(
                Self.kWeighting(sampleRate: sampleRate), vDSP_Length(Self.biquadSections))
        else {
            throw FormatError.unsupported("loudness at \(sampleRate) Hz")
        }
        self.setup = setup
        self.channels = channels
        stepFrames = max(1, Int((sampleRate * Self.stepSeconds).rounded()))
        // The decoder supplies canonical PCM order.
        weights = (0..<channels).map { channel in
            switch (channels, channel) {
            case (6..., Self.lowFrequencyChannel): 0
            case (4, 2...), (5, 3...), (6..., 4...): Self.surroundWeight
            default: 1
            }
        }
        let delayCount = 2 * Self.biquadSections + 2
        let historyCount = TruePeakDetector.tapsPerPhase - 1
        channelWork = (0..<channels).map { _ in ChannelWork(delayCount: delayCount, historyCount: historyCount) }
    }

    deinit {
        vDSP_biquad_DestroySetupD(setup)
    }

    /// Shelf, then high-pass; vDSP coefficient order.
    static func kWeighting(sampleRate: Double) -> [Double] {
        let shelfFrequency = 1681.974450955533
        let shelfGain = 3.999843853973347
        let shelfQ = 0.7071752369554196
        let shelfExponent = 0.4996667741545416
        let passFrequency = 38.13547087602444
        let passQ = 0.5003270373238773

        var k = tan(Double.pi * shelfFrequency / sampleRate)
        let high = pow(10, shelfGain / 20)
        let band = pow(high, shelfExponent)
        var a0 = 1 + k / shelfQ + k * k
        let shelf = [
            (high + band * k / shelfQ + k * k) / a0, 2 * (k * k - high) / a0, (high - band * k / shelfQ + k * k) / a0,
            2 * (k * k - 1) / a0, (1 - k / shelfQ + k * k) / a0,
        ]
        k = tan(Double.pi * passFrequency / sampleRate)
        a0 = 1 + k / passQ + k * k
        let pass = [1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / passQ + k * k) / a0]
        return shelf + pass
    }

    private struct SharedContext: @unchecked Sendable {
        let setup: vDSP_biquad_SetupD
        let interleaved: UnsafePointer<Float>
        let channels: Int
        let frames: Int
        let peak: TruePeakDetector
        let work: [ChannelWork]
    }

    public func add(_ interleaved: [Float]) {
        let frames = interleaved.count / channels
        guard frames > 0 else { return }
        let historyCount = TruePeakDetector.tapsPerPhase - 1
        let signalLength = historyCount + frames
        for work in channelWork {
            if work.floatScratch.count < signalLength { work.floatScratch = [Float](repeating: 0, count: signalLength) }
            if work.convScratch.count < frames { work.convScratch = [Float](repeating: 0, count: frames) }
            if work.doubleScratch.count < frames { work.doubleScratch = [Double](repeating: 0, count: frames) }
            if work.filtered.count < frames { work.filtered = [Double](repeating: 0, count: frames) }
        }
        interleaved.withUnsafeBufferPointer { source in
            guard let src = source.baseAddress else { return }
            let ctx = SharedContext(
                setup: setup, interleaved: src, channels: channels, frames: frames, peak: peak, work: channelWork)
            let processChannel: @Sendable (Int) -> Void = { channel in
                let work = ctx.work[channel]
                let strideCount = ctx.channels
                let count = ctx.frames
                work.floatScratch.withUnsafeMutableBufferPointer { fBuf in
                    guard let fPtr = fBuf.baseAddress else { return }
                    for i in 0..<historyCount { fPtr[i] = work.history[i] }
                    let dst = fPtr + historyCount
                    if strideCount == 1 {
                        _ = memcpy(dst, ctx.interleaved, count * MemoryLayout<Float>.stride)
                    } else {
                        var s = channel
                        for i in 0..<count {
                            dst[i] = ctx.interleaved[s]
                            s += strideCount
                        }
                    }
                    work.peak = ctx.peak.maximum(signal: fPtr, count: count, scratch: &work.convScratch)
                    for i in 0..<historyCount { work.history[i] = fPtr[count + i] }
                    work.doubleScratch.withUnsafeMutableBufferPointer { dBuf in
                        work.filtered.withUnsafeMutableBufferPointer { outBuf in
                            guard let dPtr = dBuf.baseAddress, let outPtr = outBuf.baseAddress else { return }
                            vDSP_vspdp(dst, 1, dPtr, 1, vDSP_Length(count))
                            vDSP_biquadD(ctx.setup, &work.delay, dPtr, 1, outPtr, 1, vDSP_Length(count))
                        }
                    }
                }
            }
            if channels > 1 && frames >= 8_192 {
                DispatchQueue.concurrentPerform(iterations: channels, execute: processChannel)
            } else {
                for channel in 0..<channels { processChannel(channel) }
            }
        }
        for work in channelWork {
            truePeakLinear = max(truePeakLinear, Double(work.peak))
        }
        var start = 0
        while start < frames {
            let count = min(stepFrames - stepFill, frames - start)
            for channel in 0..<channels where weights[channel] > 0 {
                var squares = 0.0
                channelWork[channel].filtered.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    vDSP_svesqD(base + start, 1, &squares, vDSP_Length(count))
                }
                stepPower += squares * weights[channel]
            }
            start += count
            stepFill += count
            if stepFill == stepFrames {
                stepPowers.append(stepPower)
                stepPower = 0
                stepFill = 0
            }
        }
    }

    /// LUFS; `nil` when everything is gated.
    public var integratedLoudness: Double? {
        guard stepPowers.count >= Self.stepsPerBlock else { return nil }
        let blockFrames = Double(stepFrames * Self.stepsPerBlock)
        let blocks = (0...(stepPowers.count - Self.stepsPerBlock)).map { start in
            stepPowers[start..<(start + Self.stepsPerBlock)].reduce(0, +) / blockFrames
        }
        let audible = blocks.filter { Self.loudness($0) > Self.absoluteGate }
        guard !audible.isEmpty else { return nil }
        let threshold = Self.loudness(audible.reduce(0, +) / Double(audible.count)) + Self.relativeGate
        let gated = audible.filter { Self.loudness($0) > threshold }
        return Self.loudness(gated.reduce(0, +) / Double(gated.count))
    }

    /// dBTP.
    public var truePeak: Double {
        // Flush interpolation without advancing the meter.
        let count = TruePeakDetector.tapsPerPhase - 1
        let silence = [Float](repeating: 0, count: count)
        var scratch = silence
        var maximum = truePeakLinear
        for work in channelWork {
            let signal = work.history + silence
            let tail = peak.maximum(signal: signal, count: count, scratch: &scratch)
            maximum = max(maximum, Double(tail))
        }
        return 20 * log10(maximum)
    }

    private static func loudness(_ power: Double) -> Double {
        loudnessOffset + 10 * log10(power)
    }
}

/// Polyphase windowed-sinc interpolation, per BS.1770-4 Annex 2.
struct TruePeakDetector: Sendable {
    static let phases = 4
    static let tapsPerPhase = 12

    /// Reversed for `vDSP_conv`; unity gain each.
    private let filters: [[Float]]

    init() {
        filters = Self.makeFilters()
    }

    private static func makeFilters() -> [[Float]] {
        let length = phases * tapsPerPhase
        let center = Double(length - 1) / 2
        let taps = (0..<length).map { index -> Double in
            let offset = (Double(index) - center) / Double(phases)
            let sinc = offset == 0 ? 1 : sin(Double.pi * offset) / (Double.pi * offset)
            let blackman =
                0.42 - 0.5 * cos(2 * Double.pi * Double(index) / Double(length - 1)) + 0.08
                * cos(4 * Double.pi * Double(index) / Double(length - 1))
            return sinc * blackman
        }
        return (0..<phases).map { phase in
            let filter = stride(from: phase, to: length, by: phases).map { taps[$0] }
            let sum = filter.reduce(0, +)
            return filter.map { Float($0 / sum) }.reversed()
        }
    }

    func maximum(signal sig: UnsafePointer<Float>, count: Int, scratch: inout [Float]) -> Float {
        let historyCount = Self.tapsPerPhase - 1
        var best: Float = 0
        scratch.withUnsafeMutableBufferPointer { resBuf in
            guard let res = resBuf.baseAddress else { return }
            for filter in filters {
                vDSP_conv(sig, 1, filter, 1, res, 1, vDSP_Length(count), vDSP_Length(Self.tapsPerPhase))
                var magnitude: Float = 0
                vDSP_maxmgv(res, 1, &magnitude, vDSP_Length(count))
                best = max(best, magnitude)
            }
            var samplePeak: Float = 0
            vDSP_maxmgv(sig + historyCount, 1, &samplePeak, vDSP_Length(count))
            best = max(best, samplePeak)
        }
        return best
    }
}
