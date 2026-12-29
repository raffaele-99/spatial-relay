import AVFoundation
import CoreMedia
import Foundation
import os

enum OutputReconfigurationGrace {
    static let durationMilliseconds: UInt64 = 5_000
    static let durationNanoseconds = durationMilliseconds * 1_000_000

    static func contains(
        startUptimeNanoseconds: UInt64,
        nowUptimeNanoseconds: UInt64
    ) -> Bool {
        guard nowUptimeNanoseconds >= startUptimeNanoseconds else { return true }
        return nowUptimeNanoseconds - startUptimeNanoseconds <= durationNanoseconds
    }
}

struct PlaybackMetrics: Sendable {
    var isRendering = false
    var seconds: Double = 0
    var scheduledFrames: UInt64 = 0
    var discardedFrames: UInt64 = 0
    var recoveries: UInt64 = 0
    var schedulingMargin: Double = 0
    var scheduledDelay: Double = 0
    var maximumWakeDelay: Double = 0
}

/// The coordinator owns this single-use player. All renderer operations run in
/// order on the playback queue. Only snapshots and signals cross that boundary.
final class LiveAudioPlayer {
    private let queue = DispatchQueue(label: "com.lucafuda.SpatialRelay.playback", qos: .userInitiated)
    private let worker: PlaybackWorker

    init(capture: SRAudioCaptureBridge, output: OutputDeviceInfo, timing: OutputTiming,
         onFailure: @escaping @Sendable (Error) -> Void) throws {
        worker = try PlaybackWorker(capture: capture, output: output, timing: timing, onFailure: onFailure)
    }

    deinit { stop() }

    func prepare() throws {
        try queue.sync { try worker.prepare() }
    }

    func start() {
        queue.async { [worker] in worker.run() }
    }

    func stop() {
        worker.requestStop()
        queue.sync { worker.detach() }
    }

    var metrics: PlaybackMetrics { worker.metrics }
    var isReconfiguring: Bool { worker.isReconfiguring }

    func updateTiming(_ timing: OutputTiming) {
        worker.updateTiming(timing)
    }
}

private final class PlaybackWorker: @unchecked Sendable {
    private struct State {
        var stop = false
        var configurationChangedAt: UInt64?
        var needsFlush = false
        var timing: OutputTiming
        var metrics = PlaybackMetrics()
    }

    private let state: OSAllocatedUnfairLock<State>
    private let capture: SRAudioCaptureBridge
    private let output: OutputDeviceInfo
    private let onFailure: @Sendable (Error) -> Void

    // Confined to the playback queue after construction.
    private let renderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let factory: PCMSampleBufferFactory
    private var timeline: LiveTimeline
    private var observers: [NSObjectProtocol] = []
    private var attached = false
    private var unavailableSince: Double?
    private var mismatchSince: Double?
    private var mismatchCount: UInt64 = 0
    private var lastCaptured: UInt64 = 0
    private var lastDropped: UInt64 = 0
    private var attemptedRestart = false
    private var stats = PlaybackMetrics()

    init(capture: SRAudioCaptureBridge, output: OutputDeviceInfo, timing: OutputTiming,
         onFailure: @escaping @Sendable (Error) -> Void) throws {
        self.capture = capture
        self.output = output
        self.onFailure = onFailure
        state = OSAllocatedUnfairLock(initialState: State(timing: timing))
        timeline = LiveTimeline(timing: timing)
        factory = try PCMSampleBufferFactory(sampleRate: timing.sampleRate)
    }

    private var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    var metrics: PlaybackMetrics { state.withLock { $0.metrics } }
    var isReconfiguring: Bool {
        guard let start = state.withLock({ $0.configurationChangedAt }) else { return false }
        return OutputReconfigurationGrace.contains(
            startUptimeNanoseconds: start, nowUptimeNanoseconds: DispatchTime.now().uptimeNanoseconds
        )
    }

    func updateTiming(_ timing: OutputTiming) {
        let changed = state.withLock { value in
            guard value.timing != timing else { return false }
            value.timing = timing
            return true
        }
        if changed { capture.wakeConsumer() }
    }

    func requestStop() {
        state.withLock { $0.stop = true }
        capture.wakeConsumer()
    }

    func prepare() throws {
        renderer.audioOutputDeviceUniqueID = output.uid
        renderer.allowedAudioSpatializationFormats = .monoAndStereo
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(renderer)
        attached = true
        for name in [NSNotification.Name.AVSampleBufferAudioRendererOutputConfigurationDidChange,
                     .AVSampleBufferAudioRendererWasFlushedAutomatically] {
            let token = NotificationCenter.default.addObserver(
                forName: name, object: renderer, queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.state.withLock { value in
                    value.configurationChangedAt = DispatchTime.now().uptimeNanoseconds
                    value.needsFlush = true
                }
                self.capture.wakeConsumer()
            }
            observers.append(token)
        }
        try prime()
    }

    /// Run silence through the same renderer before engaging mutedWhenTapped.
    /// The timebase changes asynchronously, even when the rate property is 1.
    private func prime() throws {
        let timing = timeline.timing
        let frames = UInt32((timing.sampleRate * 0.020).rounded())
        let end = Int64((timing.sampleRate * (0.090 + timing.outputLatency)).rounded())
        var cursor: Int64 = 0
        while cursor < end && renderer.isReadyForMoreMediaData {
            try checkRenderer()
            renderer.enqueue(try factory.makeBuffer(frames: frames, at: cursor))
            cursor += Int64(frames)
        }
        guard cursor > 0 else { throw RelayError.rendererFailed("the renderer rejected its startup buffer") }
        let anchor = now + 0.050
        synchronizer.setRate(1, time: .zero, atHostTime: CMTime(seconds: anchor, preferredTimescale: 1_000_000_000))
        let deadline = now + 1.5
        // There is no PCM to drain yet. Wait for the warm-up boundary before
        // checking the timebase. Only a delayed start needs another check.
        Thread.sleep(forTimeInterval: max(0, anchor + 0.120 - now))
        while now < deadline {
            try checkRenderer()
            if state.withLock({ $0.stop }) { return }
            if renderer.status == .rendering, let clock = PlaybackClock(synchronizer.timebase),
               abs(clock.presentationTime(0) - anchor) < 0.010, clock.mediaTime(at: now) >= 0.120 {
                return
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        throw RelayError.rendererFailed("the playback clock did not start")
    }

    func detach() {
        guard attached else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        synchronizer.setRate(0, time: .invalid)
        renderer.flush()
        synchronizer.removeRenderer(renderer, at: .invalid, completionHandler: nil)
        attached = false
    }

    func run() {
        do {
            while true {
                capture.waitForAudio()
                let control = state.withLock { value in
                    let changes = (stop: value.stop, flush: value.needsFlush, timing: value.timing)
                    value.needsFlush = false
                    return changes
                }
                if control.stop { return }
                try autoreleasepool {
                    try checkRenderer()
                    timeline.updateTiming(control.timing)
                    if control.flush {
                        // A paired output-change / automatic-flush notification can
                        // arrive on any thread. Always serialize flushing with writes.
                        try resetRenderer()
                    }
                    try pump()
                    stats.isRendering = renderer.status == .rendering
                    let time = synchronizer.currentTime()
                    stats.seconds = time.isNumeric ? time.seconds : 0
                    stats.schedulingMargin = timeline.schedulingMargin
                    state.withLock { $0.metrics = stats }
                }
            }
        } catch {
            if !state.withLock({ $0.stop }) { onFailure(error) }
        }
    }

    private func checkRenderer() throws {
        if renderer.status == .failed {
            throw RelayError.rendererFailed(renderer.error?.localizedDescription ?? "unknown renderer error")
        }
    }

    private func resetRenderer() throws {
        renderer.flush()
        timeline.flushed()
        if PlaybackClock(synchronizer.timebase) == nil { try prime() }
    }

    private func pump() throws {
        let captured = capture.capturedFrameCount
        let mismatches = capture.formatMismatchCount
        if captured != lastCaptured {
            lastCaptured = captured
            mismatchSince = nil
        } else if mismatches != mismatchCount && mismatchSince == nil {
            mismatchSince = now
        } else if capture.nextBlock.frameCount == 0 {
            // An idle source isn't a blocked renderer.
            unavailableSince = nil
            attemptedRestart = false
        }
        mismatchCount = mismatches
        if let mismatchSince, now - mismatchSince > 5 {
            throw RelayError.captureFailed("the tap buffer layout did not recover")
        }
        let dropped = capture.droppedFrameCount
        if dropped != lastDropped {
            lastDropped = dropped
            timeline.breakContinuity()
        }

        while true {
            let block = capture.nextBlock
            guard block.frameCount != 0 else { return }
            if state.withLock({ $0.stop || $0.needsFlush }) { return }
            let wall = now
            if let unavailableSince, wall - unavailableSince > (isReconfiguring ? 5 : 1) {
                throw RelayError.rendererFailed("could not deliver live audio on time")
            }
            guard renderer.isReadyForMoreMediaData,
                  let clock = PlaybackClock(synchronizer.timebase) else {
                if let unavailableSince, wall - unavailableSince > 0.250, !attemptedRestart {
                    // A renderer can stop accepting data without reporting failure.
                    // Try once, then let the bounded failure path restore direct audio.
                    attemptedRestart = true
                    try resetRenderer()
                    continue
                }
                if unavailableSince == nil { unavailableSince = wall }
                return
            }
            let input = CapturedAudio(block)
            stats.maximumWakeDelay = max(stats.maximumWakeDelay, wall - input.callback)
            guard let plan = timeline.schedule(input, now: wall, clock: clock) else {
                capture.discardBlock()
                stats.discardedFrames += UInt64(block.frameCount)
                if unavailableSince == nil { unavailableSince = wall }
                continue
            }
            if plan.flush {
                // Flushing may take several I/O periods. Leave the head in place
                // and check its deadline against a fresh clock after the flush.
                try resetRenderer()
                continue
            }
            let sample = try factory.makeBuffer(
                frames: block.frameCount, at: plan.frame, capture: capture, fadeIn: plan.fadeIn
            )
            renderer.enqueue(sample)
            if plan.fadeIn { stats.recoveries += 1 }
            stats.scheduledFrames += UInt64(block.frameCount)
            stats.scheduledDelay = plan.hostTime - plan.captureTime
            unavailableSince = nil
            attemptedRestart = false
        }
    }
}

final class PCMSampleBufferFactory {
    private let formatDescription: CMAudioFormatDescription
    private let timescale: CMTimeScale

    init(sampleRate: Double) throws {
        let roundedRate = sampleRate.rounded()
        guard roundedRate > 0, roundedRate <= Double(Int32.max) else {
            throw RelayError.unsupportedTapFormat("invalid sample rate \(sampleRate)")
        }
        timescale = CMTimeScale(roundedRate)

        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &format,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &description
        )
        try CoreAudioFailure.check(status, operation: "Creating the stereo PCM description")
        guard let description else {
            throw RelayError.unsupportedTapFormat("Core Media rejected the PCM description")
        }
        formatDescription = description
    }

    /// A single copy from the ring into memory owned by Core Media.
    /// Only recovery boundaries ramp in. Continuous PCM is bit-for-bit unchanged.
    func makeBuffer(
        frames: UInt32, at frame: Int64, capture: SRAudioCaptureBridge? = nil, fadeIn: Bool = false
    ) throws -> CMSampleBuffer {
        let size = Int(frames) * 2 * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        try CoreAudioFailure.check(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &blockBuffer
            ),
            operation: "Allocating an audio block"
        )
        guard let blockBuffer else {
            throw RelayError.captureFailed("Core Media did not allocate an audio buffer")
        }
        var pointer: UnsafeMutablePointer<Int8>?
        var available = 0
        try CoreAudioFailure.check(
            CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &available,
                                        totalLengthOut: nil, dataPointerOut: &pointer),
            operation: "Mapping an audio block"
        )
        guard let pointer, available == size else {
            throw RelayError.captureFailed("the audio block is incomplete")
        }
        if let capture {
            guard capture.consumeBlock(into: pointer, byteCount: UInt(size)) else {
                throw RelayError.captureFailed("the queued audio block changed")
            }
            if fadeIn {
                let count = min(Int(frames), Int(timescale) / 500)
                let samples = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: Float.self)
                for i in 0..<count {
                    let gain = Float(i + 1) / Float(count)
                    samples[i * 2] *= gain
                    samples[i * 2 + 1] *= gain
                }
            }
        } else {
            memset(pointer, 0, size)
        }

        var sampleBuffer: CMSampleBuffer?
        let presentationTime = CMTime(value: frame, timescale: timescale)
        try CoreAudioFailure.check(
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: blockBuffer,
                formatDescription: formatDescription,
                sampleCount: CMItemCount(frames),
                presentationTimeStamp: presentationTime,
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            ),
            operation: "Creating a PCM sample buffer"
        )
        guard let sampleBuffer else {
            throw RelayError.captureFailed("Core Media did not create a sample buffer")
        }
        return sampleBuffer
    }
}
