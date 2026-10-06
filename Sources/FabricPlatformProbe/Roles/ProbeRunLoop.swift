internal import AppKit

/// The asynchronous work of a running probe role: commands whose platform calls are asynchronous, and the role's
/// signal observation, submitted from main-thread callbacks and performed by `ProbeRunLoop` in a structured task
/// group, so the probe starts no unstructured task (backbone 6.4, lint L8).
///
/// ```swift
/// let jobs = ProbeJobs()
/// jobs.submit { await executor.perform(request) }     // from a distributed-notification callback
/// await ProbeRunLoop.run(application, performing: jobs, keepingAlive: [delegate, listener])
/// ```
struct ProbeJobs: Sendable {
    /// One unit of work, on the main actor like every call of the probe.
    typealias Job = @MainActor @Sendable () async -> Void

    /// The submitted work, in submission order.
    fileprivate let stream: AsyncStream<Job>
    /// Where work is submitted.
    private let continuation: AsyncStream<Job>.Continuation

    /// An empty job list.
    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Job.self, bufferingPolicy: .unbounded)
    }

    /// Submits `job`; it starts at once beside every other job, so a job that never ends (an `unregister()` whose
    /// answer the calling process does not live to see, W0-9) holds up no other.
    func submit(_ job: @escaping Job) {
        continuation.yield(job)
    }
}

/// Runs a probe role's `NSApplication` and its asynchronous work together.
@MainActor
enum ProbeRunLoop {
    /// Runs `application` on the main thread while a child of a task group starts every job of `jobs` as a child of
    /// its own group, keeping `objects` (delegates and listeners that AppKit and the notification centers hold only
    /// weakly) alive throughout; returns only by exiting, when the application stops or terminates.
    ///
    /// The main thread stays in AppKit's run loop for the life of the role, and the run loop keeps serving the main
    /// queue, so jobs that run on the main actor run between events exactly as completion handlers did, and
    /// distributed notifications, which arrive through the main queue, keep arriving.
    ///
    /// It must be called before the main task first suspends. Until then the main task runs on the main thread outside
    /// the main queue; once resumed after a suspension it runs as a main-queue block, and a run loop nested in a
    /// main-queue block never serves the main queue again, so no command or main-actor job would ever arrive. A role
    /// therefore does its asynchronous setup in a job and records its launch from there: a run loop that does not
    /// serve the main queue shows as a launch record that never appears.
    static func run(_ application: NSApplication, performing jobs: ProbeJobs, keepingAlive objects: [AnyObject]) async -> Never {
        await withDiscardingTaskGroup { group in
            group.addTask {
                await withDiscardingTaskGroup { work in
                    for await job in jobs.stream {
                        work.addTask(operation: job)
                    }
                }
            }
            withExtendedLifetime(objects) {
                application.run()
            }
            exit(EXIT_SUCCESS)
        }
        exit(EXIT_SUCCESS)
    }
}
