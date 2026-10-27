import Darwin
import FabricTestHarness
import Foundation
import Testing

/// Runs a footprint workload of the `long` suite in an exit-test child and returns what the child measured, so a
/// footprint budget measures one process that does nothing but its workload.
///
/// `FootprintSampler` reads a whole process. In the test process, the other suites of the target run at the same
/// time (`scripts/test.sh long` starts `MediaTransferLongTests` and `KeyImportFootprintLongTests` together), and
/// whatever they allocate between a baseline and a peak counts against the budget being measured: the key import's
/// setup once added about 9.5 MiB to the 4 GB transfer's growth and failed ES-B15. The child runs nothing else, so
/// its growth is the workload's alone. `.serialized` would not do: it orders only the tests of one suite.
///
/// The child inherits this process's environment, and with it the system allocator's mode (`AllocatorMode`), which the
/// allocator reads when a process starts; the measurement names that mode, so a budget that is read in one mode (ES-B15,
/// the space-efficient mode `scripts/test.sh long` launches its process in) can refuse a reading taken in the other.
///
/// The workload is named by a `FootprintWorkload`, the one value the child takes from its parent; the child prints
/// its `FootprintChildReport` behind `reportMarker`, and reports a thrown error there too, so the parent shows why a
/// workload failed instead of a bare exit status.
///
/// ```swift
/// let report = try await FootprintChild.measure(.mediaTransfer4G)
/// ```
enum FootprintChild {
    /// The prefix of the stdout line that carries the child's JSON report.
    static let reportMarker = "footprint-child-report="

    /// Runs `workload` in an exit-test child and returns the report it printed.
    static func measure(_ workload: FootprintWorkload) async throws -> FootprintChildReport {
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            [workload = workload as FootprintWorkload] in
            let report = await FootprintChild.run(workload)
            print(FootprintChild.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix(reportMarker) }) else {
            throw FootprintFailure.reportMissing
        }
        return try JSONDecoder().decode(FootprintChildReport.self, from: Data(line.dropFirst(reportMarker.count).utf8))
    }

    /// Runs `workload` in this process (the child) and reports its measurement, or the error that ended it.
    static func run(_ workload: FootprintWorkload) async -> FootprintChildReport {
        do {
            switch workload {
            case .mediaTransfer4G:
                return .measured(try await MediaTransferWorkload.run())
            case .keyImport300MB:
                return .measured(try await KeyImportLongWorkload.run())
            case .idle:
                let probe = FootprintSampler()
                let baseline = try probe.physicalFootprint()
                let peak = try await probe.peak(during: { await Task.yield() })
                return .measured(FootprintMeasurement(baseline: baseline, peak: peak.footprint, outcome: .idle))
            }
        } catch {
            return .failed(String(describing: error))
        }
    }
}

/// Which workload a footprint child runs.
enum FootprintWorkload: Codable, Sendable {
    /// ES-B15: the 4 GB encrypted file prepared, uploaded and downloaded (`MediaTransferWorkload`).
    case mediaTransfer4G
    /// EI 1.33: the 300 MB key export imported (`KeyImportLongWorkload`).
    case keyImport300MB
    /// Nothing between the baseline and the peak: what `FootprintChildTests` measures to show the child's process is
    /// not the test's.
    case idle
}

/// What a footprint child printed.
enum FootprintChildReport: Codable, Sendable {
    /// The workload ran and was measured.
    case measured(FootprintMeasurement)
    /// The workload threw this error (its description), so nothing was measured.
    case failed(String)
}

/// One workload's footprint, read in the process that ran it, and what the workload produced.
struct FootprintMeasurement: Codable, Sendable {
    /// The process that ran the workload and read its own footprint.
    let process: Int32
    /// The system allocator's mode in that process, which decides whether freed memory still counts (PN F-PN33).
    let allocator: AllocatorMode
    /// Its physical footprint just before the measured work, in bytes.
    let baseline: UInt64
    /// The largest physical footprint sampled during the work, in bytes.
    let peak: UInt64
    /// What the work produced.
    let outcome: FootprintOutcome

    /// A measurement taken by this process.
    init(baseline: UInt64, peak: UInt64, outcome: FootprintOutcome) {
        process = getpid()
        allocator = AllocatorMode(launchEnvironment: ProcessInfo.processInfo.environment)
        self.baseline = baseline
        self.peak = peak
        self.outcome = outcome
    }

    /// How far the footprint rose over the baseline during the work, in bytes.
    var growth: UInt64 { peak - min(peak, baseline) }
}

/// The system allocator's mode in a process (PN F-PN33), which a footprint budget has to know: in the default mode the
/// allocator keeps memory the process frees for later allocations, so freed buffers stay in the footprint for as long
/// as it keeps them, and the same work reads anything from what it holds to what it ever held.
enum AllocatorMode: String, Codable, Sendable, Equatable {
    /// The default mode, the app's (PN 1.15).
    case standard
    /// `MallocSpaceEfficient=1`: freed memory leaves the footprint at once, so the footprint follows what is held.
    case spaceEfficient

    /// The mode a process launched with `environment` runs in. The allocator reads `MallocSpaceEfficient` once, when the
    /// process starts, and only the value `1` turns the mode on (`0`, `2` and `yes` leave a freed 64 MB in the
    /// footprint, measured on macOS 27); nothing in the test processes sets the variable later, so the environment a
    /// process reads is its launch environment.
    init(launchEnvironment environment: [String: String]) {
        self = environment["MallocSpaceEfficient"] == "1" ? .spaceEfficient : .standard
    }
}

/// What a measured workload produced, for the parent's assertions.
enum FootprintOutcome: Codable, Sendable, Equatable {
    /// The 4 GB round trip: the source's SHA-256 and what the download produced.
    case transferred(source: Data, result: TransferResult)
    /// The key import's counts.
    case imported(KeyImportLongCounts)
    /// The idle workload produced nothing.
    case idle
}

/// The largest footprint seen while some work ran, and the work's result.
struct FootprintPeak<Value: Sendable>: Sendable {
    /// What the work returned.
    let result: Value
    /// The largest physical footprint sampled, in bytes.
    let footprint: UInt64
}

/// Reads this process's physical footprint in-process (`ProcessFootprint`, `proc_pid_rusage` on its own pid, so no
/// tool inspects the process from outside), and samples it while work runs. It reads the whole process, so a budget
/// measured with it runs in a `FootprintChild`.
struct FootprintSampler: Sendable {
    /// The interval between samples.
    static let interval = Duration.milliseconds(500)

    /// Runs `work` and samples the footprint until it returns.
    func peak<Value: Sendable>(during work: @escaping @Sendable () async throws -> Value) async throws -> FootprintPeak<Value> {
        try await withThrowingTaskGroup(of: FootprintSample<Value>.self) { group in
            group.addTask { .finished(try await work()) }
            group.addTask {
                var largest: UInt64 = 0
                while !Task.isCancelled {
                    largest = max(largest, (try? physicalFootprint()) ?? 0)
                    try? await Task.sleep(for: Self.interval)
                }
                return .sampled(largest)
            }
            guard case .finished(let value) = try await group.next() else {
                throw FootprintFailure.workDidNotFinish
            }
            group.cancelAll()
            guard case .sampled(let largest) = try await group.next() else {
                throw FootprintFailure.workDidNotFinish
            }
            return FootprintPeak(result: value, footprint: max(largest, try physicalFootprint()))
        }
    }

    /// The current physical footprint of this process in bytes, read in-process (`ProcessFootprint`).
    func physicalFootprint() throws(ProcessFootprintFailure) -> UInt64 {
        try ProcessFootprint.read().current
    }
}

/// One finished child of the sampler's group.
private enum FootprintSample<Value: Sendable>: Sendable {
    /// The work returned.
    case finished(Value)
    /// The sampler stopped with this peak.
    case sampled(UInt64)
}

/// Why the footprint could not be measured.
enum FootprintFailure: Error {
    /// The sampler ended before the work.
    case workDidNotFinish
    /// The footprint child printed no report.
    case reportMissing
}
