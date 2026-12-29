import CoreAudio
import CoreMedia
import XCTest
@testable import SpatialRelay

final class LiveTimelineTests: XCTestCase {
    private let rate = 48_000.0
    private let period = 512.0 / 48_000
    private let clock = PlaybackClock(host: 100, media: 10)

    private func route(safety: UInt32 = 0) throws -> OutputTiming {
        try OutputTiming(sampleRate: rate, deviceFrames: 7_680, streamFrames: 0,
                         safetyFrames: safety, bufferFrames: 512)
    }

    private func input(_ index: Int, jitter: Double = 0) -> CapturedAudio {
        let host = 100 + Double(index) * period
        return CapturedAudio(frames: 512, callback: host + period + jitter, host: host,
                             sample: Double(index * 512))
    }

    func testOutputTimingUsesDeviceStreamAndSafetyInFrames() throws {
        let timing = try OutputTiming(sampleRate: 44_100, deviceFrames: 100, streamFrames: 20,
                                      safetyFrames: 8, bufferFrames: 256)
        XCTAssertEqual(timing.outputLatency, 128 / 44_100.0, accuracy: 1e-10)
        XCTAssertEqual(timing.period, 256 / 44_100.0, accuracy: 1e-10)
        let large = try OutputTiming(sampleRate: rate, deviceFrames: 0, streamFrames: 0,
                                     safetyFrames: 0, bufferFrames: 2_048)
        XCTAssertGreaterThanOrEqual(large.minimumMargin, 3 * large.period)
        for (hz, device, buffer): (Double, UInt32, UInt32) in [
            (.nan, 0, 512), (0, 0, 512), (rate, .max, 512), (rate, 0, 0), (rate, 0, .max)
        ] {
            XCTAssertThrowsError(try OutputTiming(sampleRate: hz, deviceFrames: device, streamFrames: 0,
                                                  safetyFrames: 0, bufferFrames: buffer))
        }
    }

    func testFirstDeadlineUsesHardwareTimestampDespiteCallbackJitter() throws {
        var timeline = LiveTimeline(timing: try route())
        let block = input(0, jitter: 0.005)
        let plan = try XCTUnwrap(timeline.schedule(block, now: block.callback + 0.003, clock: clock))
        XCTAssertEqual(plan.captureTime, 100)
        XCTAssertEqual(plan.hostTime, 100 + period + 0.160 + timeline.schedulingMargin, accuracy: 1 / rate)
        XCTAssertEqual(plan.frame, Int64((clock.mediaTime(at: plan.hostTime) * rate).rounded()))
        XCTAssertFalse(plan.flush)
        XCTAssertFalse(plan.fadeIn)
    }

    func testContiguousFramesIgnoreSubBlockJitterAndSmallTimingRefresh() throws {
        var timeline = LiveTimeline(timing: try route())
        var next: Int64?
        for index in 0..<2_000 {
            if index == 50 { timeline.updateTiming(try route(safety: 120)) }
            if index == 200 { timeline.updateTiming(try route()) }
            let block = input(index, jitter: Double(index % 7) / 1_000)
            let plan = try XCTUnwrap(timeline.schedule(block, now: block.callback + 0.001, clock: clock))
            if let next { XCTAssertEqual(plan.frame, next) }
            XCTAssertFalse(plan.fadeIn)
            XCTAssertFalse(plan.flush)
            next = plan.frame + 512
        }
    }

    func testRelativeRateConvertsBetweenHostAndPresentationClocks() throws {
        let fast = PlaybackClock(host: 80, media: 3, rate: 1.0001)
        var timeline = LiveTimeline(timing: try route())
        let block = input(0)
        let plan = try XCTUnwrap(timeline.schedule(block, now: block.callback, clock: fast))
        XCTAssertEqual(plan.hostTime, 100 + period + 0.160 + timeline.schedulingMargin, accuracy: 1 / rate)
        XCTAssertEqual(fast.presentationTime(fast.mediaTime(at: 185)), 185, accuracy: 1e-9)
    }

    func testMissingOrFutureHostTimeUsesCallbackMinusDuration() throws {
        for timestamp: Double? in [nil, .nan, 900] {
            var timeline = LiveTimeline(timing: try route())
            let block = CapturedAudio(frames: 256, callback: 100, host: timestamp, sample: nil)
            let plan = try XCTUnwrap(timeline.schedule(block, now: 100.001, clock: clock))
            XCTAssertEqual(plan.captureTime, 100 - 256 / rate, accuracy: 1e-9)
        }
    }

    func testSampleGapAndLongPauseReanchorToCurrentCapture() throws {
        var timeline = LiveTimeline(timing: try route())
        let first = try XCTUnwrap(timeline.schedule(input(0), now: input(0).callback, clock: clock))
        for index in [2, 100_000] {
            let block = input(index)
            let plan = try XCTUnwrap(timeline.schedule(block, now: block.callback, clock: clock))
            XCTAssertEqual(plan.frame, first.frame + Int64(index * 512))
            XCTAssertTrue(plan.fadeIn)
            XCTAssertFalse(plan.flush)
        }
    }

    func testStallsDropOnlyExpiredBlocksAndReturnToOriginalDelay() throws {
        for stall in [0.300, 0.420] {
            var timeline = LiveTimeline(timing: try route())
            let first = try XCTUnwrap(timeline.schedule(input(0), now: input(0).callback, clock: clock))
            let wake = input(1).callback + stall
            var expired = 0
            for index in 1...60 {
                let block = input(index)
                let wall = max(block.callback, wake)
                guard let plan = timeline.schedule(block, now: wall, clock: clock) else {
                    expired += 1
                    continue
                }
                XCTAssertEqual(plan.frame, first.frame + Int64(index * 512))
                XCTAssertEqual(plan.fadeIn, index == expired + 1)
                XCTAssertFalse(plan.flush)
            }
            XCTAssertGreaterThan(expired, 0)
            XCTAssertLessThan(Double(expired) * period, stall + period)
            XCTAssertEqual(timeline.schedulingMargin, timeline.timing.minimumMargin)
        }
    }

    func testPlaybackFallingBehindWhileStillRunningForcesReanchor() throws {
        var timeline = LiveTimeline(timing: try route())
        let first = try XCTUnwrap(timeline.schedule(input(0), now: input(0).callback, clock: clock))
        let slow = PlaybackClock(host: clock.host + 0.300, media: clock.media)
        let block = input(1)
        let plan = try XCTUnwrap(timeline.schedule(block, now: block.callback, clock: slow))
        XCTAssertTrue(plan.flush)
        XCTAssertTrue(plan.fadeIn)
        XCTAssertEqual(plan.hostTime - first.hostTime, period, accuracy: 1 / rate)

        timeline.flushed()
        XCTAssertNil(timeline.schedule(block, now: block.callback + 0.080, clock: slow))
        let fresh = input(9)
        let restart = try XCTUnwrap(timeline.schedule(fresh, now: fresh.callback, clock: slow))
        XCTAssertFalse(restart.flush)
        XCTAssertTrue(restart.fadeIn)
        XCTAssertEqual(restart.hostTime - first.hostTime, period * 9, accuracy: 1 / rate)
    }

    func testTransientClockDriftIsIgnoredButSustainedDriftIsBounded() throws {
        var timeline = LiveTimeline(timing: try route())
        let shifted = PlaybackClock(host: clock.host - 0.007, media: clock.media)
        for index in 0...7 {
            let block = input(index)
            let plan = try XCTUnwrap(timeline.schedule(
                block, now: block.callback, clock: index == 1 || index >= 3 ? shifted : clock
            ))
            XCTAssertEqual(plan.fadeIn, index == 6)
            XCTAssertFalse(plan.flush)
        }
    }

    func testMarginCountsSeparateIncidentsAndRelaxesOnlyAtBoundary() {
        var margin = SchedulingMargin()
        for i in 0..<40 { margin.observe(lateAt: Double(i) / 1_000, shortfall: 0.1) }
        XCTAssertEqual(margin.extra, 0)
        margin.observe(lateAt: 0.150, shortfall: 0.001)
        XCTAssertEqual(margin.extra, 0.010)
        for index in 1...24 { margin.observe(lateAt: Double(index) + 1, shortfall: 0.012) }
        XCTAssertEqual(margin.extra, 0.040)
        margin.relaxAtBoundary(now: 54.9)
        XCTAssertEqual(margin.extra, 0.040)
        margin.relaxAtBoundary(now: 55)
        XCTAssertEqual(margin.extra, 0)
    }

    func testOccasionalLongStallsDoNotAccumulateLatency() {
        var margin = SchedulingMargin()
        for i in 0..<100 { margin.observe(lateAt: Double(i) * 4, shortfall: 0.300) }
        XCTAssertEqual(margin.extra, 0)
    }

    func testRepeatedSchedulingDelaysAdaptToMeasuredDeficit() throws {
        var timeline = LiveTimeline(timing: try route())
        let base = timeline.schedulingMargin
        for index in 0...80 {
            let block = input(index)
            let wake = input(index - index % 20).callback + 0.032
            let plan = timeline.schedule(block, now: max(block.callback, wake), clock: clock)
            if index < 2 { XCTAssertNil(plan) } else { XCTAssertNotNil(plan) }
            if index >= 20 {
                XCTAssertEqual(timeline.schedulingMargin, base + 0.025, accuracy: 0.0001)
                XCTAssertEqual(plan?.fadeIn, index == 20)
            }
        }
    }

    func testClockAndJitterReplayAcrossRatesAndBlockSizes() throws {
        // Simulate minutes of audio without sleeping or involving any device.
        // A producer and renderer with the same clock skew should remain
        // frame-contiguous even through variable callback delays.
        for hz in [44_100.0, 48_000.0, 96_000.0] {
            for frames: UInt32 in [64, 128, 512, 1_024, 2_048] {
                let output = try OutputTiming(sampleRate: hz, deviceFrames: 384, streamFrames: 16,
                                              safetyFrames: 32, bufferFrames: frames)
                var timeline = LiveTimeline(timing: output)
                let skew = 0.99989
                let playback = PlaybackClock(host: 10_000, media: 3, rate: skew)
                let duration = Double(frames) / hz / skew
                var previous = Int64(-1)
                var wake = 0.0
                for index in 0..<10_000 {
                    let captured = playback.host + Double(index) * duration
                    let jitter = Double((index * 19) % 47) * 0.0001
                    let block = CapturedAudio(frames: frames, callback: captured + duration,
                                              host: captured, sample: Double(index) * Double(frames))
                    wake = max(wake, block.callback + jitter)
                    let plan = try XCTUnwrap(timeline.schedule(block, now: wake, clock: playback))
                    if plan.flush || plan.fadeIn || (index > 0 && plan.frame != previous + Int64(frames)) {
                        return XCTFail("Discontinuity at \(hz) Hz, \(frames) frames, callback \(index)")
                    }
                    previous = plan.frame
                }
            }
        }
    }

    func testIndependentClockDriftDoesNotAccumulateUnboundedDelay() throws {
        for skew in [0.9999, 1.0001] {
            var timeline = LiveTimeline(timing: try route())
            let playback = PlaybackClock(host: 100, media: 10, rate: skew)
            let targetDelay = period + timeline.timing.outputLatency + timeline.schedulingMargin
            var corrections = 0
            for index in 0..<56_250 {
                let block = input(index)
                var plan = try XCTUnwrap(timeline.schedule(block, now: block.callback, clock: playback))
                if plan.flush {
                    timeline.flushed()
                    plan = try XCTUnwrap(timeline.schedule(block, now: block.callback, clock: playback))
                }
                if plan.fadeIn { corrections += 1 }
                if abs((plan.hostTime - plan.captureTime) - targetDelay) > 0.0051 {
                    return XCTFail("Delay escaped its bound at \(index)")
                }
            }
            XCTAssertGreaterThan(corrections, 0)
            XCTAssertLessThanOrEqual(corrections, 13)
        }
    }
}

final class CaptureBridgeTests: XCTestCase {
    private func stamp(_ sample: Double) -> AudioTimeStamp {
        var time = AudioTimeStamp()
        time.mHostTime = mach_absolute_time()
        time.mSampleTime = sample
        time.mRateScalar = 1.00002
        time.mFlags = [.hostTimeValid, .sampleTimeValid, .rateScalarValid]
        return time
    }

    private func data(_ samples: [Float]) -> Data {
        samples.withUnsafeBytes { Data($0) }
    }

    private func read(_ bridge: SRAudioCaptureBridge, frames: Int) -> [Float] {
        var output = [Float](repeating: 0, count: 2 * frames)
        let consumed = output.withUnsafeMutableBytes { bytes in
            bridge.consumeBlock(into: bytes.baseAddress!, byteCount: UInt(bytes.count))
        }
        XCTAssertTrue(consumed)
        return output
    }

    func testFullTimestampTravelsWithStereoBlock() throws {
        let bridge = SRAudioCaptureBridge()
        let time = stamp(1_234)
        let samples: [Float] = [0.25, -0.5, -0.75, 0.125, 0.2, -0.4]
        bridge.debugEnqueue(data(samples), time: time)
        let head = bridge.nextBlock
        XCTAssertEqual(head.frameCount, 3)
        XCTAssertEqual(head.inputTime.mSampleTime, time.mSampleTime)
        XCTAssertEqual(head.inputTime.mHostTime, time.mHostTime)
        XCTAssertEqual(head.inputTime.mRateScalar, time.mRateScalar)
        XCTAssertEqual(head.inputTime.mFlags, time.mFlags)
        XCTAssertGreaterThanOrEqual(head.callbackHostTime, time.mHostTime)
        let input = CapturedAudio(head)
        XCTAssertEqual(try XCTUnwrap(input.host), CMClockMakeHostTimeFromSystemUnits(time.mHostTime).seconds)
        XCTAssertEqual(input.sample, 1_234)
        XCTAssertGreaterThanOrEqual(input.callback, try XCTUnwrap(input.host))
        XCTAssertEqual(bridge.peakLevel, 0.75)
        XCTAssertEqual(bridge.peakLevel, 0)
        XCTAssertEqual(read(bridge, frames: 3), samples)
        XCTAssertEqual(bridge.nextBlock.frameCount, 0)
        XCTAssertEqual(bridge.availableFrameCount, 0)
        XCTAssertEqual(bridge.capturedFrameCount, 3)
    }

    func testUnflaggedAndInvalidTimestampFieldsAreIgnored() {
        let bridge = SRAudioCaptureBridge()
        var time = stamp(10)
        time.mFlags = []
        bridge.debugEnqueue(data([1, 1]), time: time)
        XCTAssertNil(CapturedAudio(bridge.nextBlock).host)
        XCTAssertNil(CapturedAudio(bridge.nextBlock).sample)
        bridge.discardBlock()
        time = stamp(.nan)
        time.mHostTime = 0
        bridge.debugEnqueue(data([1, 1]), time: time)
        XCTAssertNil(CapturedAudio(bridge.nextBlock).host)
        XCTAssertNil(CapturedAudio(bridge.nextBlock).sample)
    }

    func testPartialReadLeavesBothChannelsAndMetadataIntact() {
        let bridge = SRAudioCaptureBridge()
        bridge.debugEnqueueLeft(data([1, 2, 3]), right: data([-1, -2, -3]), time: stamp(10))
        bridge.debugEnqueue(data([4, -4]), time: stamp(13))
        var small: Float = 0
        XCTAssertFalse(bridge.consumeBlock(into: &small, byteCount: 4))
        XCTAssertEqual(bridge.nextBlock.inputTime.mSampleTime, 10)
        XCTAssertEqual(bridge.availableFrameCount, 4)
        XCTAssertEqual(read(bridge, frames: 3), [1, -1, 2, -2, 3, -3])
        XCTAssertEqual(bridge.nextBlock.inputTime.mSampleTime, 13)
        bridge.discardBlock()
        XCTAssertEqual(bridge.availableFrameCount, 0)
    }

    func testFrameOverflowRejectsWholeBlockAndWrapsStereoInOrder() {
        let bridge = SRAudioCaptureBridge()
        let frames = 65_534
        bridge.debugEnqueue(Data(count: frames * 8), time: stamp(0))
        let next: [Float] = [1, -1, 2, -2, 3, -3, 4, -4]
        bridge.debugEnqueue(data(next), time: stamp(Double(frames)))
        XCTAssertEqual(bridge.capturedFrameCount, UInt64(frames))
        XCTAssertEqual(bridge.droppedFrameCount, 4)
        XCTAssertEqual(bridge.nextBlock.frameCount, UInt32(frames))
        bridge.discardBlock()
        bridge.debugEnqueue(data(next), time: stamp(Double(frames + 4)))
        XCTAssertEqual(bridge.nextBlock.inputTime.mSampleTime, Double(frames + 4))
        XCTAssertEqual(read(bridge, frames: 4), next)
        XCTAssertEqual(bridge.availableFrameCount, 0)
    }

    func testDescriptorOverflowNeverSeparatesTimestampsFromSamples() {
        let bridge = SRAudioCaptureBridge()
        for index in 0...2_048 {
            bridge.debugEnqueue(data([Float(index), 0]), time: stamp(Double(index)))
        }
        XCTAssertEqual(bridge.droppedFrameCount, 1)
        XCTAssertEqual(bridge.capturedFrameCount, 2_048)
        bridge.discardBlock()
        bridge.debugEnqueue(data([2_049, 0]), time: stamp(2_049))
        for index in 1..<2_048 {
            XCTAssertEqual(bridge.nextBlock.inputTime.mSampleTime, Double(index))
            XCTAssertEqual(read(bridge, frames: 1), [Float(index), 0])
        }
        XCTAssertEqual(bridge.nextBlock.inputTime.mSampleTime, 2_049)
        XCTAssertEqual(read(bridge, frames: 1), [2_049, 0])
        XCTAssertEqual(bridge.availableFrameCount, 0)
    }

    func testConcurrentProductionAndConsumptionAcrossRingWraps() {
        let bridge = SRAudioCaptureBridge()
        let iterations = 20_000
        let finished = expectation(description: "Producer completed")
        let deadline = DispatchTime.now() + 15
        DispatchQueue.global(qos: .userInitiated).async {
            defer { finished.fulfill() }
            var sample: Double = 0
            for i in 0..<iterations {
                let frames = 16 + (i % 32)
                while bridge.availableFrameCount > 16_384 {
                    if DispatchTime.now() > deadline { return }
                    Thread.sleep(forTimeInterval: 0.0001)
                }
                var time = AudioTimeStamp()
                time.mSampleTime = sample
                time.mFlags = [.sampleTimeValid]
                let data = [Float](repeating: Float(i), count: frames * 2).withUnsafeBytes { Data($0) }
                bridge.debugEnqueue(data, time: time)
                sample += Double(frames)
            }
        }
        var sample = 0
        var index = 0
        while index < iterations && DispatchTime.now() < deadline {
            if bridge.nextBlock.frameCount == 0 { bridge.waitForAudio() }
            let block = bridge.nextBlock
            if block.frameCount == 0 { continue }
            let frames = Int(block.frameCount)
            guard block.inputTime.mSampleTime == Double(sample), frames == 16 + index % 32,
                  read(bridge, frames: frames).allSatisfy({ $0 == Float(index) }) else {
                XCTFail("PCM and timestamp diverged after \(index) blocks")
                break
            }
            sample += frames
            index += 1
        }
        wait(for: [finished], timeout: 16)
        XCTAssertEqual(index, iterations)
        XCTAssertEqual(bridge.droppedFrameCount, 0)
        XCTAssertEqual(bridge.availableFrameCount, 0)
        XCTAssertEqual(bridge.capturedFrameCount, UInt64(sample))
    }

    func testCoreMediaOwnsScheduledPCMAndPreservesFramePTS() throws {
        let bridge = SRAudioCaptureBridge()
        let factory = try PCMSampleBufferFactory(sampleRate: 48_000)
        let original: [Float] = [0.5, -0.125, -0.25, 0.75]
        bridge.debugEnqueue(data(original), time: stamp(0))
        let sample = try factory.makeBuffer(frames: 2, at: 123_456, capture: bridge)
        XCTAssertEqual(sample.presentationTimeStamp, CMTime(value: 123_456, timescale: 48_000))
        XCTAssertEqual(sample.numSamples, 2)
        XCTAssertEqual(bridge.availableFrameCount, 0)
        bridge.debugEnqueue(Data(count: 65_536 * 8), time: stamp(2))
        XCTAssertEqual(try pcm(sample), original)
        let silence = try factory.makeBuffer(frames: 2, at: 0)
        XCTAssertEqual(try pcm(silence), [0, 0, 0, 0])
    }

    func testRecoveryRampIsStereoAndStopsAfterTwoMilliseconds() throws {
        let bridge = SRAudioCaptureBridge()
        let factory = try PCMSampleBufferFactory(sampleRate: 48_000)
        let samples = (0..<128).flatMap { _ in [Float(1), Float(-1)] }
        bridge.debugEnqueue(data(samples), time: stamp(0))
        let output = try pcm(factory.makeBuffer(frames: 128, at: 0, capture: bridge, fadeIn: true))
        for index in 0..<128 {
            let expected = min(1, Float(index + 1) / 96)
            XCTAssertEqual(output[2 * index], expected)
            XCTAssertEqual(output[2 * index + 1], -expected)
        }
    }

    private func pcm(_ sample: CMSampleBuffer) throws -> [Float] {
        let buffer = try XCTUnwrap(sample.dataBuffer)
        var result = [Float](repeating: 0, count: sample.numSamples * 2)
        let status = result.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        XCTAssertEqual(status, noErr)
        return result
    }
}

final class ContinuityTests: XCTestCase {
    typealias Frame = SIMD2<Float>

    private func sequence() -> [Frame] {
        var seed: UInt32 = 1729
        func sign() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return seed > 0x80000000 ? 0.00003 : -0.00003
        }
        return (0..<48_000).map { _ in Frame(sign(), sign()) }
    }

    private func stream(_ samples: [Frame], start: Double = 0) -> ProbeStream {
        var stream = ProbeStream(capacity: samples.count)
        stream.samples = samples
        stream.stamps = [(0, start)]
        return stream
    }

    func testKnownDelayAndDifferentCaptureOffsets() throws {
        let signal = sequence()
        let original = stream([.zero, .zero] + signal, start: 5)
        let output = stream([.zero] + signal + [.zero], start: 5.072 + 1 / ProbeStream.rate)
        let result = try Continuity(input: original, output: output)
        XCTAssertTrue(result.clean)
        XCTAssertEqual(result.checked, 48_000)
        XCTAssertEqual(try XCTUnwrap(result.delays.min()), 72, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(result.delays.max()), 72, accuracy: 1e-9)
        XCTAssertNoThrow(try result.validate(maximumDelayMS: 87, expectedLoss: 0, tolerance: 512))
        XCTAssertThrowsError(try result.validate(maximumDelayMS: 65, expectedLoss: 0, tolerance: 512))
    }

    func testPerfectPCMStillFailsWithExcessiveDelayOrClockStep() throws {
        let original = stream(sequence())
        var received = stream(original.samples, start: 0.300)
        let stale = try Continuity(input: original, output: received)
        XCTAssertTrue(stale.clean)
        XCTAssertThrowsError(try stale.validate(maximumDelayMS: 87, expectedLoss: 0, tolerance: 512))
        received.stamps = [(0, 0.065), (24_000, 0.580)]
        let jump = try Continuity(input: original, output: received)
        XCTAssertTrue(jump.clean)
        XCTAssertThrowsError(try jump.validate(maximumDelayMS: 87, expectedLoss: 0, tolerance: 512))
    }

    func testSingleDroppedOrDuplicatedFrameIsDetected() throws {
        let original = sequence()
        var missing = original
        missing.remove(at: 128 * 40)
        let dropped = try Continuity(input: stream(original), output: stream(missing))
        XCTAssertFalse(dropped.clean)
        XCTAssertEqual(dropped.skipped, 1)
        var repeated = original
        repeated.insert(original[128 * 40 - 1], at: 128 * 40)
        let doubled = try Continuity(input: stream(original), output: stream(repeated))
        XCTAssertFalse(doubled.clean)
        XCTAssertEqual(doubled.repeated, 1)
    }

    func testMissingChannelSilentBlockAndTruncatedEndFail() throws {
        let original = sequence()
        var silent = original
        silent[10_001].y = 0
        let channel = try Continuity(input: stream(original), output: stream(silent))
        XCTAssertEqual(channel.damaged, 1)
        XCTAssertFalse(channel.clean)
        silent.replaceSubrange(12_800..<13_312, with: Array(repeating: .zero, count: 512))
        let gap = try Continuity(input: stream(original), output: stream(silent))
        XCTAssertEqual(gap.unmatched, 512)
        XCTAssertFalse(gap.clean)
        let cut = try Continuity(input: stream(original), output: stream(Array(original.dropLast(128))))
        XCTAssertFalse(cut.clean)
        XCTAssertEqual(cut.lastOffset, 128)
    }

    func testRejectsSwappedChannelsAndUnrelatedOrSilentSignal() {
        let original = sequence()
        let leftRight = original.map { Frame($0.y, $0.x) }
        XCTAssertThrowsError(try Continuity(input: stream(original), output: stream(leftRight)))
        XCTAssertThrowsError(try Continuity(input: stream(original), output: stream(original.reversed())))
        XCTAssertThrowsError(try Continuity(input: stream(original), output: stream(Array(repeating: .zero, count: 1024))))
    }
}
