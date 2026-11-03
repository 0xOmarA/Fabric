import FabricAPI
import FabricCore
import FabricNet
import FabricSync
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization

/// Forwards every request and records the trace of each bootstrap chunk request (`BootstrapSyncRequest`), so a test
/// follows the coordinator's received bytes of exactly that request, and counts the chunk requests that failed.
final class ChunkTraceRecorder: RequestSender {
    /// The sender that answers.
    private let inner: any RequestSender
    /// The traces of the chunk requests, in issue order.
    private let recorded = Mutex<[TraceID]>([])
    /// The number of chunk requests that ended in a failure, for tasks waiting for one.
    private let failures = CountWaiters()

    /// A recorder in front of `inner`.
    init(_ inner: any RequestSender) {
        self.inner = inner
    }

    /// Records a chunk request's trace, then forwards.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is BootstrapSyncRequest else {
            return try await inner.send(endpoint, scope: scope, options: options)
        }
        recorded.withLock { $0.append(options.trace) }
        do {
            return try await inner.send(endpoint, scope: scope, options: options)
        } catch {
            _ = failures.increment()
            throw error
        }
    }

    /// Forwards a read.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await inner.read(endpoint, scope: scope, options: options)
    }

    /// The chunk requests' traces so far.
    var traces: [TraceID] {
        recorded.withLock { $0 }
    }

    /// The chunk requests that ended in a failure so far.
    var failureCount: Int {
        failures.count
    }

    /// Returns once at least `count` chunk requests ended in a failure (`.cancelled` when the waiting task is cancelled
    /// first).
    func untilFailures(atLeast count: Int) async -> CountWait {
        await failures.wait(atLeast: count)
    }
}

/// Drives a bootstrap job whose chunk bodies the proxy throttles on its virtual clock, one throttle step at a time,
/// moving the coordinator's clocks `gap` after every step the coordinator received (C82, ES 4.4).
///
/// Each step goes like this: the test awaits a new received total of the chunk's request on the coordinator's
/// progress board (a tracked stream, so no poll), moves the coordinator's clocks by `gap`, and lets the proxy write
/// the next step. Bytes therefore reach the coordinator at most `gap` of its time apart, while the whole body takes
/// as many gaps as it has steps, far beyond the request's first-byte and idle deadlines together: a coordinator that
/// cut a flowing body on its total time, or a deadline that never restarted, would end it. A chunk is over once the
/// job reports its first unit committed after the chunk's request (it applies a chunk only once the whole body is
/// in), and the job is tracked work of the fixture's clocks, so `settle()` tells the next chunk request from the
/// job's end.
struct ThrottledBootstrap {
    /// The fixture.
    let fixture: EngineFixture
    /// The job's unit commits.
    let observer: RecordingSyncObserver
    /// The job's chunk requests.
    let traces: ChunkTraceRecorder
    /// The coordinator time moved after each step received.
    let gap: Duration

    /// Runs `job` to its end as described, and returns its end and how many steps the coordinator received.
    func drain(_ job: BootstrapJob) async throws -> ThrottledDrain {
        let ended = Flag()
        let task = fixture.net.clocks.activity.root("sync.bootstrapJob") { () async -> Result<BootstrapReport, SyncEngineFailure> in
            let result: Result<BootstrapReport, SyncEngineFailure>
            do throws(SyncEngineFailure) {
                result = .success(try await job.drain())
            } catch {
                result = .failure(error)
            }
            ended.raise()
            return result
        }
        var steps = 0
        var chunk = 0
        while true {
            await fixture.net.clocks.settle()
            guard !ended.isRaised, traces.traces.count > chunk else {
                break
            }
            do {
                steps += try await flow(traces.traces[chunk], index: chunk)
            } catch {
                task.cancel()
                throw error
            }
            chunk += 1
        }
        return ThrottledDrain(report: try await task.value.get(), steps: steps)
    }

    /// Lets the body of the chunk request carrying `trace` (the `index`th) through step by step until the job commits a
    /// unit of it; returns the steps the coordinator received. The request ending in a failure instead (Fabric cut the
    /// flowing body) fails the drain at once (`ThrottledBootstrapFailure.chunkCut`), before the job's backoff.
    private func flow(_ trace: TraceID, index: Int) async throws -> Int {
        let unitsBefore = observer.unitCount
        let failuresBefore = traces.failureCount
        var received = 0
        var steps = 0
        while true {
            switch await nextStep(of: trace, above: received, orUnitAbove: unitsBefore, orFailureAbove: failuresBefore) {
            case .bytes(let total):
                received = total
                steps += 1
                await fixture.net.advance(by: gap, step: gap)
                try await fixture.net.proxy.advanceClock(by: .milliseconds(100))
            case .applied:
                return steps
            case .cut:
                throw ThrottledBootstrapFailure.chunkCut(index: index, afterSteps: steps)
            }
        }
    }

    /// The first of: a received total of `trace` above `received`, a unit commit beyond `unitsBefore`, or a chunk
    /// request failure beyond `failuresBefore` that no unit of this chunk preceded.
    private func nextStep(of trace: TraceID, above received: Int, orUnitAbove unitsBefore: Int, orFailureAbove failuresBefore: Int) async -> FlowStep {
        let board = fixture.net.coordinator.progress
        let observer = observer
        let traces = traces
        return await withTaskGroup(of: FlowStep?.self, returning: FlowStep.self) { group in
            group.addTask {
                for await bytes in board.receivedBytes(of: trace) where bytes.total > received {
                    return .bytes(bytes.total)
                }
                return nil
            }
            group.addTask {
                await observer.untilUnits(atLeast: unitsBefore + 1)
                return Task.isCancelled ? nil : .applied
            }
            group.addTask {
                guard await traces.untilFailures(atLeast: failuresBefore + 1) == .reached else {
                    return nil
                }
                // A chunk's units commit only after its whole body arrived, and the job reports each commit before it
                // sends the next chunk request, so a failure of a later chunk always finds this chunk's unit counted.
                return observer.unitCount > unitsBefore ? .applied : .cut
            }
            var first: FlowStep = .applied
            for await step in group {
                if let step {
                    first = step
                    break
                }
            }
            group.cancelAll()
            return first
        }
    }
}

/// What came first while a throttled chunk flowed.
private enum FlowStep: Sendable {
    /// The coordinator received bytes up to this total.
    case bytes(Int)
    /// The job committed a unit of the chunk: the body was in.
    case applied
    /// The chunk request ended in a failure before any unit of it committed: the body was cut.
    case cut
}

/// Why a throttled bootstrap was stopped before its end.
enum ThrottledBootstrapFailure: Error, Equatable {
    /// The chunk request at `index` ended in a failure after `afterSteps` throttle steps, before any unit of it
    /// committed: Fabric cut the flowing body.
    case chunkCut(index: Int, afterSteps: Int)
}

/// How a throttled bootstrap ended.
struct ThrottledDrain: Sendable {
    /// The job's report.
    let report: BootstrapReport
    /// The throttle steps the coordinator received, across every chunk.
    let steps: Int
}
