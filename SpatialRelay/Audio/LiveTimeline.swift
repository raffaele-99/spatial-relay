import CoreAudio
import CoreMedia
import Foundation

/// All durations in this file are seconds. Only the media cursor is in frames.
struct OutputTiming: Equatable, Sendable {
    let sampleRate: Double
    let outputLatency: Double
    let period: Double

    init(sampleRate: Double, deviceFrames: UInt32, streamFrames: UInt32,
         safetyFrames: UInt32, bufferFrames: UInt32) throws {
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000,
              bufferFrames > 0, Double(bufferFrames) <= sampleRate * 0.25 else {
            throw RelayError.unsupportedTapFormat("invalid output sample rate or I/O period")
        }
        let frames = Double(deviceFrames) + Double(streamFrames) + Double(safetyFrames)
        guard frames <= sampleRate * 2 else {
            throw RelayError.rendererFailed("invalid output latency")
        }
        self.sampleRate = sampleRate
        outputLatency = frames / sampleRate
        period = Double(bufferFrames) / sampleRate
    }

    // The renderer can accept and silently miss buffers with less lead.
    // Reserve more time for routes whose I/O blocks exceed the tested 512/48k.
    var minimumMargin: Double { max(0.060, period * 3) }
}

/// A paired snapshot, including the relative rate of the output and host clocks.
/// A media-frame cursor ceases to be a capture cursor after the first discontinuity.
struct PlaybackClock {
    let host: Double
    let media: Double
    let rate: Double

    init(host: Double, media: Double, rate: Double = 1) {
        self.host = host
        self.media = media
        self.rate = rate
    }

    init?(_ timebase: CMTimebase) {
        var rate: Double = 0
        var media = CMTime.invalid
        var host = CMTime.invalid
        let status = CMSyncGetRelativeRateAndAnchorTime(
            timebase, relativeTo: CMClockGetHostTimeClock(),
            relativeRateOut: &rate, anchorTimeOut: &media, relativeToAnchorTimeOut: &host
        )
        guard status == noErr, media.isNumeric, host.isNumeric, (0.95...1.05).contains(rate) else {
            return nil
        }
        self.init(host: host.seconds, media: media.seconds, rate: rate)
    }

    func presentationTime(_ seconds: Double) -> Double {
        host + (seconds - media) / rate
    }

    func mediaTime(at seconds: Double) -> Double {
        media + (seconds - host) * rate
    }
}

struct CapturedAudio {
    let frames: UInt32
    let callback: Double
    let host: Double?
    let sample: Double?

    init(frames: UInt32, callback: Double, host: Double?, sample: Double?) {
        self.frames = frames
        self.callback = callback
        self.host = host
        self.sample = sample
    }

    init(_ block: SRCaptureBlock) {
        let timestamp = block.inputTime
        let hostValid = timestamp.mFlags.contains(.hostTimeValid) && timestamp.mHostTime != 0
        let sampleValid = timestamp.mFlags.contains(.sampleTimeValid) && timestamp.mSampleTime.isFinite
        self.init(
            frames: block.frameCount,
            callback: CMClockMakeHostTimeFromSystemUnits(block.callbackHostTime).seconds,
            host: hostValid ? CMClockMakeHostTimeFromSystemUnits(timestamp.mHostTime).seconds : nil,
            sample: sampleValid ? timestamp.mSampleTime : nil
        )
    }
}

/// Only a real loss of headroom increases the margin. Count distinct incidents,
/// not every old block after a single stall. Don't hunt downward during music.
struct SchedulingMargin {
    private(set) var extra: Double = 0
    private var lastIncident: Double?
    private var strikes = 0

    mutating func observe(lateAt now: Double, shortfall: Double) {
        if let lastIncident {
            if now - lastIncident < 0.100 { return }
            if now - lastIncident > 3 { strikes = 0 }
        }
        lastIncident = now
        strikes += 1
        if strikes >= 2 {
            // Cover the observed deficit in one step with a little room for
            // jitter. One long outage must never turn into permanent latency.
            let step = max(0.010, ((shortfall + 0.004) / 0.005).rounded(.up) * 0.005)
            extra = min(0.040, extra + step)
            strikes = 0
        }
    }

    mutating func relaxAtBoundary(now: Double) {
        if let lastIncident, now - lastIncident >= 30 {
            extra = 0
            strikes = 0
            self.lastIncident = nil
        }
    }
}

struct LiveTimeline {
    struct Presentation {
        let frame: Int64
        let captureTime: Double
        let hostTime: Double
        let flush: Bool
        let fadeIn: Bool
    }

    private(set) var timing: OutputTiming
    private var margin = SchedulingMargin()
    private var nextFrame: Int64?
    private var expectedSample: Double?
    private var expectedHost: Double?
    private var driftCount = 0
    private var needsFade = false
    private var queuedEnd: Int64?

    init(timing: OutputTiming) {
        self.timing = timing
    }

    var schedulingMargin: Double { timing.minimumMargin + margin.extra }

    // A HAL timing refresh can be as small as one frame. Let the normal
    // playhead error thresholds decide whether a re-anchor is needed.
    mutating func updateTiming(_ timing: OutputTiming) {
        self.timing = timing
    }

    mutating func flushed() {
        queuedEnd = nil
        breakContinuity()
    }

    mutating func breakContinuity() {
        expectedHost = nil
        expectedSample = nil
        nextFrame = nil
        driftCount = 0
        needsFade = true
    }

    /// A nil result discards exactly this block. No expired audio is retimed to "now".
    mutating func schedule(_ block: CapturedAudio, now: Double, clock: PlaybackClock) -> Presentation? {
        let rate = timing.sampleRate
        let duration = Double(block.frames) / rate
        let quantum = max(timing.period, duration)
        let inputHost = block.host.flatMap { $0.isFinite && $0 <= block.callback + 0.002 ? $0 : nil }
        let captured = inputHost ?? (block.callback - duration)
        let sampleJump = expectedSample.map { expected in
            block.sample.map { abs($0 - expected) > 0.5 } ?? false
        } ?? false
        let hostJump = expectedHost.map { abs(captured - $0) > max(0.012, duration) } ?? false
        if sampleJump || hostJump { breakContinuity() }
        if nextFrame == nil { margin.relaxAtBoundary(now: now) }

        let earliest = captured + quantum + timing.outputLatency
        // Account for the route even if a block is still ahead of the synchronizer.
        // A past digital deadline cannot be met by enqueueing faster.
        let minimumLead = max(0.045, timing.period * 2)
        let deadline = now + timing.outputLatency + minimumLead
        let shortfall = deadline - (earliest + schedulingMargin)
        if shortfall > 0 {
            margin.observe(lateAt: now, shortfall: shortfall)
            breakContinuity()
        }
        let target = earliest + schedulingMargin
        guard target >= deadline else { return nil }

        let predictedHost = nextFrame.map { clock.presentationTime(Double($0) / rate) }
        let error = (predictedHost ?? target) - target
        driftCount = abs(error) > 0.005 ? driftCount + 1 : 0
        let tooLate = predictedHost.map { $0 < deadline } ?? false
        if abs(error) >= 0.015 || driftCount >= 4 || tooLate {
            breakContinuity()
        }

        let raw = (clock.mediaTime(at: target) * rate).rounded()
        guard raw.isFinite, raw >= 0, raw < Double(Int64.max) - Double(UInt32.max) else {
            breakContinuity()
            return nil
        }
        let frame = nextFrame ?? Int64(raw)
        let flush = queuedEnd.map { frame < $0 } ?? false
        let presentation = Presentation(
            frame: frame, captureTime: captured, hostTime: clock.presentationTime(Double(frame) / rate),
            flush: flush, fadeIn: needsFade
        )
        needsFade = false
        nextFrame = frame + Int64(block.frames)
        queuedEnd = nextFrame
        expectedSample = block.sample.map { $0 + Double(block.frames) }
        expectedHost = captured + duration
        return presentation
    }
}
