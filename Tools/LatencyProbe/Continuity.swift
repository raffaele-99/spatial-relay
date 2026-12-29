import Foundation

/// Each timestamp is the time of the first sample in a block. Indices here
/// are local to each tap. The two private aggregate devices start independently.
struct ProbeStream {
    static let rate = 48_000.0
    var samples: [SIMD2<Float>] = []
    var stamps: [(index: Int, host: Double)] = []

    init(capacity: Int) {
        samples.reserveCapacity(capacity)
        stamps.reserveCapacity(capacity / 32)
    }

    mutating func append(_ data: UnsafeRawPointer, count: Int, host: Double) {
        stamps.append((samples.count, host))
        data.withMemoryRebound(to: SIMD2<Float>.self, capacity: count) { pointer in
            samples.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count))
        }
    }

    func host(_ index: Int) -> Double {
        var lo = 0, hi = stamps.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if stamps[mid].index <= index { lo = mid } else { hi = mid }
        }
        return stamps[lo].host + Double(index - stamps[lo].index) / Self.rate
    }

    var active: Range<Int>? {
        let signal: (SIMD2<Float>) -> Bool = { abs($0.x) + abs($0.y) > 0.00001 }
        guard let first = samples.firstIndex(where: signal), let last = samples.lastIndex(where: signal) else { return nil }
        return first..<(last + 1)
    }
}

struct Continuity {
    // Use signs only to find candidates. Confirm alignment with normalized
    // correlation of both channels, including polarity and silent spans.
    private static let window = 128
    private(set) var checked = 0
    private(set) var unmatched = 0
    private(set) var skipped = 0
    private(set) var repeated = 0
    private(set) var damaged = 0
    private(set) var delays: [Double] = []
    private(set) var firstOffset = 0
    private(set) var lastOffset = 0
    private(set) var shortestCorrelation: Float = 1

    private static func key(_ samples: [SIMD2<Float>], _ index: Int) -> UInt64 {
        var result = UInt64(0)
        for i in index..<(index + 32) {
            let frame = samples[i]
            result = (result << 2) | (frame.x < 0 ? 2 : 0) | (frame.y < 0 ? 1 : 0)
        }
        return result
    }

    init(input: ProbeStream, output: ProbeStream) throws {
        guard !input.stamps.isEmpty, !output.stamps.isEmpty,
              let src = input.active, let dst = output.active,
              src.count >= Self.window, dst.count >= Self.window else {
            throw ProbeError("Missing test signal. Check capture permission and the selected route.")
        }
        let source = input.samples, received = output.samples
        var positions = [UInt64: Int]()
        // Sparse anchors bound both memory and offline search time.
        for index in stride(from: src.lowerBound, through: src.upperBound - 32, by: 32) {
            positions[Self.key(source, index)] = index
        }
        var next: Int?
        for start in stride(from: dst.lowerBound, to: dst.upperBound, by: Self.window) {
            let count = min(Self.window, dst.upperBound - start)
            checked += count
            var candidate: Int?
            if count >= 64 {
                for offset in 0...min(63, count - 32) {
                    if let match = positions[Self.key(received, start + offset)] {
                        candidate = match - offset
                        break
                    }
                }
            }
            guard let index = candidate ?? next, index >= 0, index + count <= source.count else {
                unmatched += count
                continue
            }
            var dot = SIMD2<Float>.zero, left = dot, right = dot
            var different = 0
            for i in 0..<count {
                let x = source[index + i], y = received[start + i]
                dot += x * y
                left += x * x
                right += y * y
                // Two independent tap conversions can move near-zero samples
                // across zero. Count exact zeros or unambiguous sign reversals.
                if (y.x == 0 && abs(x.x) > 0.000008) || (y.y == 0 && abs(x.y) > 0.000008)
                    || ((x.x < 0) != (y.x < 0) && min(abs(x.x), abs(y.x)) > 0.000008)
                    || ((x.y < 0) != (y.y < 0) && min(abs(x.y), abs(y.y)) > 0.000008) { different += 1 }
            }
            let score = min(dot.x / max(1e-18, sqrt(left.x * right.x)),
                            dot.y / max(1e-18, sqrt(left.y * right.y)))
            guard score >= 0.90 else {
                unmatched += count
                continue
            }
            if let next {
                let delta = index - next
                if delta > 0 { skipped += delta }
                if delta < 0 { repeated -= delta }
            } else {
                firstOffset = index - src.lowerBound
            }
            lastOffset = src.upperBound - (index + count)
            next = index + count
            damaged += different
            shortestCorrelation = min(shortestCorrelation, score)
            delays.append((output.host(start) - input.host(index)) * 1_000)
        }
        guard !delays.isEmpty, checked - unmatched > min(src.count, dst.count) / 2 else {
            throw ProbeError("Low correlation. The test cannot establish continuity for this output.")
        }
    }

    var clean: Bool {
        unmatched == 0 && skipped == 0 && repeated == 0 && damaged == 0 &&
        abs(firstOffset) < 2 && abs(lastOffset) < 2
    }

    func validate(maximumDelayMS: Double, expectedLoss: Int, tolerance: Int) throws {
        guard let low = delays.min(), let high = delays.max(), low > 0,
              high <= maximumDelayMS, high - low <= 3 else {
            throw ProbeError("Out-of-budget delay or clock drift.")
        }
        if expectedLoss == 0 {
            guard clean else { throw ProbeError("Continuity check failed.") }
            return
        }
        // A recovery fade and the two partially matched analysis windows can
        // extend the measured gap a little beyond the expired capture frames.
        guard repeated == 0, abs(firstOffset) < 2, abs(lastOffset) < 2,
              abs(skipped - expectedLoss) <= tolerance, abs(unmatched - expectedLoss) <= tolerance,
              damaged <= tolerance else {
            throw ProbeError("Unexpected loss, repeat or truncation during recovery.")
        }
    }

    func report() {
        let ordered = delays.sorted()
        let first = delays.prefix(20).sorted()
        let last = delays.suffix(20).sorted()
        let quantile: (Double) -> Double = { ordered[Int(Double(ordered.count - 1) * $0)] }
        print("frames checked \(checked), unmatched \(unmatched), skipped \(skipped), repeated \(repeated), sign or silence errors \(damaged), leading/trailing offsets \(firstOffset)/\(lastOffset)")
        print(String(format: "delay ms   median %.3f   p99 %.3f   min %.3f   max %.3f   first %.3f   last %.3f   min correlation %.5f",
                     quantile(0.5), quantile(0.99), ordered[0], ordered[ordered.count - 1],
                     first[first.count / 2], last[last.count / 2], shortestCorrelation))
    }
}

struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
