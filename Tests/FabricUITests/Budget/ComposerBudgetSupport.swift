import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricUI
import FabricWork
import Foundation
import Synchronization

/// Percentiles of measured durations.
enum ComposerPercentile {
    /// The `fraction` percentile (0 to 1) of `samples`, nearest rank; zero for no samples.
    static func of(_ samples: [Duration], _ fraction: Double) -> Duration {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else {
            return .zero
        }
        let rank = min(sorted.count - 1, max(0, Int((fraction * Double(sorted.count)).rounded(.up)) - 1))
        return sorted[rank]
    }
}

/// Three parallel sequential writers on the test's scratch disk, each writing 4 MB chunks and flushing them, the
/// parallel-writer load of attack report X2 (backbone F4), until cancelled.
enum ComposerDiskLoad {
    /// Runs `body` once each of three writers has flushed its first chunk under `folder`, and stops them when it
    /// returns.
    static func around<Result: Sendable>(in folder: URL, _ body: @MainActor () async throws -> Result) async throws -> Result {
        let started = ComposerTally()
        return try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<3 {
                group.addTask {
                    try await write(to: folder.appending(path: "load-\(index).bin"), started: started)
                }
            }
            defer { group.cancelAll() }
            await started.until(3)
            return try await body()
        }
    }

    /// Writes and flushes 4 MB chunks to `file` until cancelled, truncating every 64 MB; counts `started` after the
    /// first flush.
    @concurrent private static func write(to file: URL, started: ComposerTally) async throws {
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let chunk = Data(repeating: 0xA5, count: 4 * 1024 * 1024)
        var written = 0
        while !Task.isCancelled {
            try handle.write(contentsOf: chunk)
            try handle.synchronize()
            if written == 0 {
                started.increment()
            }
            written += chunk.count
            if written >= 64 * 1024 * 1024 {
                try handle.truncate(atOffset: 0)
                written = 0
            }
            await Task.yield()
        }
    }
}

/// A message sender that notes when each send reaches the send submitter (the moment the echo is recorded in memory,
/// DC 12.8) and forwards it there.
final class EchoTimingSender: MessageSending {
    /// The account's send submitter over the real inbox.
    private let submitter: SendSubmitter
    /// The instants sends arrived, in order.
    private let arrivals = Mutex<[ContinuousClock.Instant]>([])
    /// Counts arrivals, so a test waits for one on a real signal.
    let arrived = ComposerTally()

    /// A sender forwarding to `submitter`.
    init(submitter: SendSubmitter) {
        self.submitter = submitter
    }

    /// The arrival instants so far.
    var instants: [ContinuousClock.Instant] {
        arrivals.withLock { $0 }
    }

    /// Notes the arrival, then records the echo and the command.
    func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure) {
        arrivals.withLock { $0.append(ContinuousClock.now) }
        arrived.increment()
        try await submitter.submit(send)
    }
}

/// A process-signal sink that drops everything (the benchmark has no owner to wake).
struct ComposerSilentSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals ever arrive.
    func incoming() -> AsyncStream<ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// A sealing key that is always available.
struct ComposerBenchKey: SealingKeyProvider {
    /// The key: 32 fixed bytes.
    private let key = try! SealingKey(SecretBytes(Array(repeating: 9, count: 32)))

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

/// A count a test can wait for.
final class ComposerTally: Sendable {
    /// The count and the tests waiting for a value.
    private let state = Mutex(ComposerTallyState())

    /// A count of zero.
    init() {}

    /// Adds one and wakes the tests waiting for the new value.
    func increment() {
        let ready = state.withLock { state in
            state.count += 1
            let reached = state.watchers.filter { state.count >= $0.count }
            state.watchers.removeAll { state.count >= $0.count }
            return reached
        }
        ready.forEach { $0.continuation.resume() }
    }

    /// Suspends until the count reaches `count`.
    func until(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let reached = state.withLock { state in
                guard state.count < count else {
                    return true
                }
                state.watchers.append(ComposerTallyWatcher(count: count, continuation: continuation))
                return false
            }
            if reached {
                continuation.resume()
            }
        }
    }
}

/// The tally's state.
private struct ComposerTallyState {
    /// The count.
    var count = 0
    /// Tests waiting for a value.
    var watchers: [ComposerTallyWatcher] = []
}

/// A test waiting for a value.
private struct ComposerTallyWatcher {
    /// The value awaited.
    let count: Int
    /// The test's continuation.
    let continuation: CheckedContinuation<Void, Never>
}
