import AppKit
import FabricJSON
import FabricTestHarness
import Foundation

/// Event-driven waits on a launched suite bundle (docs/TESTING.md section 2, "Waiting"): the report file's writes and
/// the app's termination wake them, never a poll or a deadline. A wait that never ends is left to the runner's
/// no-progress watchdog, which names it; an app that ends first fails the wait at once.
///
/// ```swift
/// let connected = try await report.line("callPhase", from: app) { (try? $0.decode(String.self, at: "phase")) == "connected" }
/// await AppBundleRig.quitAwaitingExit(app)
/// ```
extension AppReport {
    /// The first line whose `event` is `event` and that `matches`, once `app` has written it. Every write to the report
    /// file (a kqueue source on it) and `app`'s termination (KVO on `isTerminated`) wake the wait, which reads the
    /// whole file again, so a line written before the wait began counts; an app that ends without the line fails it.
    @MainActor
    func line(_ event: String, from app: NSRunningApplication, matching matches: (JSONView) -> Bool) async throws -> JSONView {
        let wakeups = try LaunchWakeups.watching(report: file, app: app)
        defer { wakeups.cancel() }
        let continuation = wakeups.continuation
        let found = await withTaskCancellationHandler {
            for await _ in wakeups.stream {
                if let line = lines().first(where: { (try? $0.decode(String.self, at: "event")) == event && matches($0) }) {
                    return LaunchWaitOutcome.found(line)
                }
                if app.isTerminated {
                    return .appEnded
                }
            }
            return .cancelled
        } onCancel: {
            continuation.finish()
        }
        switch found {
        case .found(let line): return line
        case .appEnded: throw LaunchWaitError.appEnded(waitingFor: event, reported: events)
        case .cancelled: throw LaunchWaitError.cancelled(waitingFor: event)
        }
    }
}

extension AppBundleRig {
    /// Asks `application` to quit and returns once it has terminated, woken by KVO on `isTerminated`. There is no
    /// deadline and no forced end: an app that never quits leaves the wait to the runner's watchdog.
    @MainActor
    static func quitAwaitingExit(_ application: NSRunningApplication) async {
        await awaitExit(application, after: { application.terminate() })
    }

    /// Returns once `application` has terminated by itself, woken by KVO on `isTerminated`: the wait for an instance
    /// that ends on its own, such as a second instance that hands its activation to the first. It never asks the app
    /// to quit and has no deadline; the wait is registered with `PendingWaits`, so a hang names it.
    @MainActor
    static func awaitExit(_ application: NSRunningApplication) async {
        await awaitExit(application, after: {})
    }

    /// Arms the termination observation, runs `start` and returns once `application` has terminated; one wake-up is
    /// pending from the start, so an app that ended before the observation was armed is seen at once.
    @MainActor
    private static func awaitExit(_ application: NSRunningApplication, after start: () -> Void) async {
        let (ended, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let observation = LaunchWakeups.observeTermination(of: application, continuation)
        defer { observation.invalidate() }
        start()
        continuation.yield()
        await PendingWaits.shared.awaiting("\(application.bundleIdentifier ?? "the app") (pid \(application.processIdentifier)) to exit") {
            await withTaskCancellationHandler {
                for await _ in ended where application.isTerminated {
                    return
                }
            } onCancel: {
                continuation.finish()
            }
        }
    }
}

/// Why a launch wait failed.
enum LaunchWaitError: Error, Equatable {
    /// The app terminated before it reported `waitingFor`; it had reported these events.
    case appEnded(waitingFor: String, reported: [String])
    /// The waiting task was cancelled.
    case cancelled(waitingFor: String)
}

/// How a report wait ended.
private enum LaunchWaitOutcome {
    /// The line arrived.
    case found(JSONView)
    /// The app terminated without it.
    case appEnded
    /// The waiting task was cancelled.
    case cancelled
}

/// The wake-ups of a report wait: a kqueue source on the report file for its writes and a KVO observation of the app's
/// termination, both feeding one stream that holds at most one pending wake-up (the waiter reads the state afresh).
/// It is armed with one wake-up pending, so the waiter reads the file once before any write.
private final class LaunchWakeups {
    /// The wake-ups.
    let stream: AsyncStream<Void>
    /// Feeds `stream`; finishing it ends the waiter's loop.
    let continuation: AsyncStream<Void>.Continuation
    /// The report file's source; its cancel handler closes the file.
    private let source: any DispatchSourceFileSystemObject
    /// The app's termination.
    private let observation: NSKeyValueObservation

    /// Wake-ups armed on `stream`'s parts.
    private init(
        stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation, source: any DispatchSourceFileSystemObject,
        observation: NSKeyValueObservation
    ) {
        self.stream = stream
        self.continuation = continuation
        self.source = source
        self.observation = observation
    }

    /// Arms the wake-ups of `report` and `app`. The report is created empty if the app has not created it yet, never
    /// truncated, as `SuiteReportFile` itself creates it.
    static func watching(report: URL, app: NSRunningApplication) throws -> LaunchWakeups {
        do {
            try Data().write(to: report, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            // The app created it first: watch that one.
        }
        let handle = try FileHandle(forReadingFrom: report)
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: handle.fileDescriptor, eventMask: [.write, .extend], queue: DispatchQueue(label: "fabric.tests.app-report"))
        source.setEventHandler { continuation.yield() }
        source.setCancelHandler { try? handle.close() }
        source.resume()
        let observation = observeTermination(of: app, continuation)
        continuation.yield()
        return LaunchWakeups(stream: stream, continuation: continuation, source: source, observation: observation)
    }

    /// A KVO observation that wakes `continuation` whenever `app`'s `isTerminated` changes. Made outside the main actor,
    /// so the handler is nonisolated: AppKit may call it from any thread.
    nonisolated static func observeTermination(of app: NSRunningApplication, _ continuation: AsyncStream<Void>.Continuation) -> NSKeyValueObservation {
        app.observe(\.isTerminated) { _, _ in continuation.yield() }
    }

    /// Stops both sources and ends the stream.
    func cancel() {
        observation.invalidate()
        source.cancel()
        continuation.finish()
    }
}
