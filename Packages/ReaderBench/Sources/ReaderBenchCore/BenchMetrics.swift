import CBenchMetrics
import Dispatch
import Foundation

/// Prevents the compiler from eliminating benchmarked computations.
@inline(never)
public func blackHole<T>(_ value: T) {
    withUnsafePointer(to: value) { ptr in
        rb_black_hole(ptr)
    }
}

/// Measurements captured for a single benchmark execution.
public struct BenchMetrics: Codable, Equatable, Sendable {
    public var wallP50Ms: Double
    public var wallP90Ms: Double
    public var wallMinMs: Double
    public var wallMaxMs: Double
    public var cpuP50Ms: Double
    /// Peak physical memory footprint observed during the dedicated memory pass (bytes).
    public var peakMemoryBytes: UInt64
    /// Peak physical memory increase above the pre-iteration baseline (bytes).
    public var peakMemoryDeltaBytes: UInt64
    /// Cumulative malloc/calloc/realloc call count during one iteration.
    public var allocationCount: UInt64
    /// Cumulative allocated bytes during one iteration.
    public var allocatedBytes: UInt64
    /// Number of timed iterations used to compute wall and CPU percentiles.
    public var iterations: Int

    public init(
        wallP50Ms: Double,
        wallP90Ms: Double,
        wallMinMs: Double,
        wallMaxMs: Double,
        cpuP50Ms: Double,
        peakMemoryBytes: UInt64,
        peakMemoryDeltaBytes: UInt64,
        allocationCount: UInt64,
        allocatedBytes: UInt64,
        iterations: Int
    ) {
        self.wallP50Ms = wallP50Ms
        self.wallP90Ms = wallP90Ms
        self.wallMinMs = wallMinMs
        self.wallMaxMs = wallMaxMs
        self.cpuP50Ms = cpuP50Ms
        self.peakMemoryBytes = peakMemoryBytes
        self.peakMemoryDeltaBytes = peakMemoryDeltaBytes
        self.allocationCount = allocationCount
        self.allocatedBytes = allocatedBytes
        self.iterations = iterations
    }
}

/// Result of running one named benchmark case.
public struct BenchResult: Codable, Equatable, Sendable {
    public var id: String
    public var family: String
    public var tier: String
    public var input: String
    public var metrics: BenchMetrics

    public init(id: String, family: String, tier: String, input: String, metrics: BenchMetrics) {
        self.id = id
        self.family = family
        self.tier = tier
        self.input = input
        self.metrics = metrics
    }
}

/// Pure statistical helpers for benchmark samples.
public enum BenchStatistics {
    /// Computes an interpolated percentile in `[0, 100]` using linear interpolation (R-7 / NumPy default).
    /// Returns `0` for an empty sample array.
    public static func percentile(_ p: Double, of samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        if sorted.count == 1 { return sorted[0] }
        let clamped = min(max(p, 0), 100) / 100.0
        let position = clamped * Double(sorted.count - 1)
        let lowerIndex = Int(floor(position))
        let upperIndex = Int(ceil(position))
        if lowerIndex == upperIndex {
            return sorted[lowerIndex]
        }
        let weight = position - Double(lowerIndex)
        return sorted[lowerIndex] * (1.0 - weight) + sorted[upperIndex] * weight
    }

    public static func p50(_ samples: [Double]) -> Double {
        percentile(50, of: samples)
    }

    public static func p90(_ samples: [Double]) -> Double {
        percentile(90, of: samples)
    }

    public static func mean(_ samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0 }
        return samples.reduce(0, +) / Double(samples.count)
    }
}

/// Controls warmup and iteration counts for a benchmark case.
public struct BenchRunConfig: Equatable, Sendable {
    public var warmupIterations: Int
    public var minIterations: Int
    public var maxIterations: Int
    /// Maximum total wall time (seconds) to spend collecting timed samples for one benchmark.
    public var maxDurationSeconds: Double

    public init(
        warmupIterations: Int = 1,
        minIterations: Int = 5,
        maxIterations: Int = 25,
        maxDurationSeconds: Double = 4.0
    ) {
        self.warmupIterations = max(0, warmupIterations)
        self.minIterations = max(1, minIterations)
        self.maxIterations = max(self.minIterations, maxIterations)
        self.maxDurationSeconds = max(0.05, maxDurationSeconds)
    }

    public static let standard = BenchRunConfig(
        warmupIterations: 1,
        minIterations: 5,
        maxIterations: 15,
        maxDurationSeconds: 2.0
    )
    public static let heavy = BenchRunConfig(
        warmupIterations: 1,
        minIterations: 3,
        maxIterations: 5,
        maxDurationSeconds: 3.0
    )
    public static let veryHeavy = BenchRunConfig(
        warmupIterations: 0,
        minIterations: 1,
        maxIterations: 2,
        maxDurationSeconds: 6.0
    )
}

/// Measures wall time (p50/p90), CPU time, peak memory footprint, and malloc allocation counts.
/// Wall/CPU passes run without any malloc logger or sampler overhead; memory and allocations
/// are measured in a dedicated pass immediately afterward.
public enum BenchRunner {
    public static func measure(
        config: BenchRunConfig = .standard,
        body: () throws -> Void
    ) throws -> BenchMetrics {
        rb_promote_benchmark_thread()
        for _ in 0..<config.warmupIterations {
            try autoreleasepool {
                try body()
            }
        }

        let clock = ContinuousClock()
        let overallStart = clock.now
        var wallSamplesMs: [Double] = []
        var cpuSamplesMs: [Double] = []
        wallSamplesMs.reserveCapacity(config.maxIterations)
        cpuSamplesMs.reserveCapacity(config.maxIterations)

        for iteration in 0..<config.maxIterations {
            let cpuStart = rb_cpu_time_ns()
            let iterStart = clock.now
            try autoreleasepool {
                try body()
            }
            let elapsed = iterStart.duration(to: clock.now)
            let cpuEnd = rb_cpu_time_ns()

            let wallMs = durationMilliseconds(elapsed)
            let cpuNs = cpuEnd >= cpuStart ? (cpuEnd - cpuStart) : 0
            wallSamplesMs.append(wallMs)
            cpuSamplesMs.append(Double(cpuNs) / 1_000_000.0)

            let totalElapsed = durationMilliseconds(overallStart.duration(to: clock.now)) / 1000.0
            if iteration + 1 >= config.minIterations && totalElapsed >= config.maxDurationSeconds {
                break
            }
        }

        // Dedicated memory & allocation pass (isolated from wall-time passes).
        rb_malloc_pressure_relief()
        let baselineFootprint = rb_phys_footprint_bytes()
        let peakSampler = PeakFootprintSampler(initial: baselineFootprint)
        peakSampler.start()
        rb_malloc_tracking_begin()
        var bodyError: Error?
        autoreleasepool {
            do {
                try body()
            } catch {
                bodyError = error
            }
            peakSampler.sampleNow()
        }
        let allocStats = rb_malloc_tracking_end()
        let peakFootprint = peakSampler.stop()
        if let bodyError {
            throw bodyError
        }

        let delta = peakFootprint > baselineFootprint ? (peakFootprint - baselineFootprint) : 0
        return BenchMetrics(
            wallP50Ms: roundMetric(BenchStatistics.p50(wallSamplesMs)),
            wallP90Ms: roundMetric(BenchStatistics.p90(wallSamplesMs)),
            wallMinMs: roundMetric(wallSamplesMs.min() ?? 0),
            wallMaxMs: roundMetric(wallSamplesMs.max() ?? 0),
            cpuP50Ms: roundMetric(BenchStatistics.p50(cpuSamplesMs)),
            peakMemoryBytes: peakFootprint,
            peakMemoryDeltaBytes: delta,
            allocationCount: allocStats.allocation_count,
            allocatedBytes: allocStats.allocated_bytes,
            iterations: wallSamplesMs.count
        )
    }

    private static func durationMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    private static func roundMetric(_ value: Double) -> Double {
        (value * 1_000.0).rounded() / 1_000.0
    }
}

private final class PeakFootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64
    private var timer: DispatchSourceTimer?

    init(initial: UInt64) {
        self.peak = initial
    }

    func start() {
        let queue = DispatchQueue(label: "com.reader.bench.footprint-sampler", qos: .utility)
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + .milliseconds(2), repeating: .milliseconds(2), leeway: .milliseconds(1))
        source.setEventHandler { [weak self] in
            self?.sampleNow()
        }
        lock.lock()
        timer = source
        lock.unlock()
        source.resume()
    }

    func sampleNow() {
        let current = rb_phys_footprint_bytes()
        lock.lock()
        if current > peak {
            peak = current
        }
        lock.unlock()
    }

    func stop() -> UInt64 {
        sampleNow()
        lock.lock()
        let activeTimer = timer
        timer = nil
        let result = peak
        lock.unlock()
        activeTimer?.cancel()
        return result
    }
}
