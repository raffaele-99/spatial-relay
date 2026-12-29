import CoreAudio
import CoreMedia
import Foundation

// Nothing here is part of the app target. The source has its own process
// so the observer can tap only the probe's renderer, never the entire device.
private let hardware = AudioHardwareClient()
private let rate = ProbeStream.rate

private func objectIDs(_ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var address = propertyAddress(selector)
    var size: UInt32 = 0
    try CoreAudioFailure.check(AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size),
                               operation: "Reading test device list size")
    guard size > 0 else { return [] }
    var result = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    let status = result.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
    }
    try CoreAudioFailure.check(status, operation: "Reading test devices")
    return result
}

private func process(_ pid: pid_t) throws -> AudioObjectID {
    let processes = try objectIDs(kAudioHardwarePropertyProcessObjectList).filter { object in
        var address = propertyAddress(kAudioProcessPropertyPID)
        var candidate: pid_t = -1
        var size = UInt32(MemoryLayout.size(ofValue: candidate))
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &candidate) == noErr && pid == candidate
    }
    guard processes.count == 1 else { throw ProbeError("Could not identify a unique test process for PID \(pid).") }
    return processes[0]
}

private func device(_ kind: String) throws -> OutputDeviceInfo {
    if kind == "airpods" {
        let output = try hardware.defaultOutputDevice()
        guard output.name.lowercased().contains("airpods"), output.sampleRate == rate else {
            throw ProbeError("AirPods at 48 kHz must already be the default output.")
        }
        return output
    }
    func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = propertyAddress(selector)
        var value: CFString = "" as CFString
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value as String : nil
    }
    for id in try objectIDs(kAudioHardwarePropertyDevices) {
        guard let name = string(id, kAudioObjectPropertyName), name == "BlackHole 2ch",
              let uid = string(id, kAudioDevicePropertyDeviceUID) else { continue }
        var hz = 0.0
        var size = UInt32(MemoryLayout.size(ofValue: hz))
        var address = propertyAddress(kAudioDevicePropertyNominalSampleRate)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &hz) == noErr,
              hz == rate else { continue }
        return OutputDeviceInfo(id: id, uid: uid, name: name, sampleRate: hz)
    }
    throw ProbeError("BlackHole 2ch at 48 kHz is required for silent tests.")
}

private func withTap<T>(pid: pid_t, output: OutputDeviceInfo, muted: Bool, capture: SRAudioCaptureBridge,
                        run: () throws -> T) throws -> T {
    let description = CATapDescription()
    description.name = "Spatial Relay test signal"
    description.processes = [try process(pid)]
    description.isPrivate = true
    description.isExclusive = false
    description.isMixdown = true
    description.isMono = false
    description.muteBehavior = muted ? .mutedWhenTapped : .unmuted
    description.deviceUID = output.uid
    description.stream = 0
    var tap = AudioObjectID(kAudioObjectUnknown)
    try CoreAudioFailure.check(AudioHardwareCreateProcessTap(description, &tap), operation: "Creating test tap")
    defer { hardware.destroyTap(tap) }
    let format = try hardware.tapFormat(tap)
    guard format.mSampleRate == rate else { throw ProbeError("Unexpected tap sample rate.") }
    let aggregate = try hardware.createAggregateDevice(tapUID: hardware.tapUID(tap))
    defer { hardware.destroyAggregateDevice(aggregate) }
    try capture.startCapturingDevice(aggregate, format: format)
    defer { try? capture.stop() }
    return try run()
}

// Intercept only worker reads. The HAL callback and production scheduler are
// unchanged. A deliberate stall stops this consumer while the input ring fills.
private final class MeasuredInput: SRAudioCaptureBridge {
    var stream: ProbeStream
    private var scratch = [Float](repeating: 0, count: 65_536 * 2)
    private var stall: Double
    private var after: Int

    init(seconds: Double, stall: Double) {
        stream = ProbeStream(capacity: Int((seconds + 2) * rate))
        self.stall = stall
        after = Int((0.35 + seconds * 0.45) * rate)
        super.init()
    }

    override func waitForAudio() {
        super.waitForAudio()
        if stall > 0 && stream.samples.count >= after {
            Thread.sleep(forTimeInterval: stall)
            stall = 0
        }
    }

    override func consumeBlock(into destination: UnsafeMutableRawPointer, byteCount: UInt) -> Bool {
        let block = CapturedAudio(nextBlock)
        guard let stamp = block.host, super.consumeBlock(into: destination, byteCount: byteCount) else { return false }
        stream.append(destination, count: Int(block.frames), host: stamp)
        return true
    }

    override func discardBlock() {
        let bytes = UInt(nextBlock.frameCount) * 8
        scratch.withUnsafeMutableBytes { data in
            if !consumeBlock(into: data.baseAddress!, byteCount: bytes) { super.discardBlock() }
        }
    }
}

private func measure(route: String, seconds: Double, stall: Double) throws {
    let output = try device(route)
    let timing = try hardware.outputTiming(device: output.id, sampleRate: rate)
    print(String(format: "%@ 48 kHz, period %.3f ms, output allowance %.3f ms, stall %.1f ms",
                 route, timing.period * 1000, timing.outputLatency * 1000, stall * 1000))
    let source = Process()
    let control = Pipe(), status = Pipe()
    source.executableURL = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("signal")
    source.arguments = [String(output.id)]
    source.standardInput = control
    source.standardOutput = status
    try source.run()
    defer {
        try? control.fileHandleForWriting.close()
        source.waitUntilExit()
    }
    guard status.fileHandleForReading.availableData == Data("ready\n".utf8) else {
        throw ProbeError("Signal generator could not start.")
    }
    let input = MeasuredInput(seconds: seconds, stall: stall)
    let observer = SRAudioCaptureBridge()
    var observed = ProbeStream(capacity: Int((seconds + 2) * rate))
    let player = try LiveAudioPlayer(capture: input, output: output, timing: timing) { error in
        print("Renderer failed", error.localizedDescription)
    }
    try player.prepare()
    defer { player.stop() }
    try withTap(pid: getpid(), output: output, muted: false, capture: observer) {
        try withTap(pid: source.processIdentifier, output: output, muted: true, capture: input) {
            player.start()
            defer { player.stop() }
            let start = ProcessInfo.processInfo.systemUptime + 0.35
            var playing = false
            var buffer = [Float](repeating: 0, count: 65_536 * 2)
            while true {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if elapsed > seconds + 0.6 + stall { break }
                let active = (0..<seconds).contains(elapsed)
                if active != playing {
                    try control.fileHandleForWriting.write(contentsOf: Data([active ? 103 : 115]))
                    playing = active
                }
                observer.waitForAudio()
                while observer.nextBlock.frameCount > 0 {
                    let block = CapturedAudio(observer.nextBlock)
                    try buffer.withUnsafeMutableBytes { bytes in
                        guard let host = block.host,
                              observer.consumeBlock(into: bytes.baseAddress!, byteCount: UInt(block.frames) * 8) else {
                            throw ProbeError("Missing observer data or timestamp.")
                        }
                        observed.append(bytes.baseAddress!, count: Int(block.frames), host: host)
                    }
                }
            }
        }
    }
    guard observer.droppedFrameCount == 0, input.droppedFrameCount == 0 else {
        throw ProbeError("The measurement exceeded a tap's ring capacity.")
    }
    let metrics = player.metrics
    print(String(format: "scheduled %llu, expired %llu, recoveries %llu, margin %.1f ms, maximum input wait %.3f ms",
                 metrics.scheduledFrames, metrics.discardedFrames, metrics.recoveries, metrics.schedulingMargin * 1000,
                 metrics.maximumWakeDelay * 1000))
    let result = try Continuity(input: input.stream, output: observed)
    result.report()
    let periodFrames = Int((timing.period * rate).rounded())
    guard metrics.isRendering, metrics.scheduledFrames > 0,
          abs(result.checked - Int(seconds * rate)) <= 4 * periodFrames else {
        throw ProbeError("Incomplete observation.")
    }
    // This is a digital tap-to-tap budget. Bluetooth is downstream of the
    // output tap. Allow two I/O blocks and 5 ms for tap alignment.
    let budget = 1_000 * (timing.minimumMargin + 2 * timing.period + 0.005)
    try result.validate(maximumDelayMS: budget, expectedLoss: Int(metrics.discardedFrames),
                        tolerance: max(256, periodFrames))
    if stall == 0 {
        guard metrics.discardedFrames == 0, metrics.recoveries == 0 else {
            throw ProbeError("Unexpected scheduler recovery.")
        }
    } else {
        guard metrics.recoveries == 1, metrics.discardedFrames > 0,
              abs(Double(metrics.discardedFrames) / rate - stall) < timing.minimumMargin else {
            throw ProbeError("Recovery check failed.")
        }
    }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 3, ["blackhole", "airpods"].contains(args[0]),
          let seconds = Double(args[1]), (2...120).contains(seconds),
          let stallMS = Double(args[2]), stallMS == 0 || (100...800).contains(stallMS) else {
        throw ProbeError("Expected blackhole or airpods, 2–120 seconds, and 0 or 100–800 ms of delay.")
    }
    try measure(route: args[0], seconds: seconds, stall: stallMS / 1_000)
    print("PASS")
} catch {
    print("FAIL", error.localizedDescription)
    exit(1)
}
