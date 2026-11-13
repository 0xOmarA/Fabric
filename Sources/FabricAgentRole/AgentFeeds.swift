package import FabricCore
internal import FabricNotify
package import FabricRuntime
package import Foundation
internal import Synchronization
internal import os

/// The lifecycle's events, gathered from every source into one ordered stream (`AgentLifecycle.run`): the process
/// signals, `SIGTERM`, AppKit's termination requests and the bundle's `Info.plist` on disk. Both streams are tracked
/// (backbone 3.7), so a test that composes the role's parts on a manual clock sees each event's work end before its
/// `advance` or `settle` returns.
package final class AgentEventFeed: Sendable {
    /// The stream the lifecycle reads.
    package let events: TrackedStream<AgentEvent>
    /// Feeds `events`.
    private let continuation: TrackedStream<AgentEvent>.Continuation
    /// The stop requests the stop bound waits for; only the first one matters, so one is kept.
    package let stopRequests: TrackedStream<StopRequest>
    /// Feeds `stopRequests`.
    private let stopContinuation: TrackedStream<StopRequest>.Continuation

    /// An empty feed.
    package init() {
        let pair = TrackedStream<AgentEvent>.makeStream(bufferingPolicy: .unbounded)
        events = pair.stream
        continuation = pair.continuation
        let stops = TrackedStream<StopRequest>.makeStream(bufferingPolicy: .bufferingOldest(1))
        stopRequests = stops.stream
        stopContinuation = stops.continuation
    }

    /// Adds `event`.
    package func send(_ event: AgentEvent) {
        continuation.yield(event)
    }

    /// The process was asked to end (`SIGTERM`, or AppKit's termination request): the lifecycle hears `terminate`, and
    /// the stop bound starts counting.
    package func requestStop(_ request: StopRequest) {
        send(.terminate)
        stopContinuation.yield(request)
    }
}

/// The runtime's safety pass reaches the lifecycle as `safetyPassRan`, so the disk-build check rides on that wakeup
/// (PN 1.4).
extension AgentEventFeed: SafetyPassObserver {
    /// Adds `safetyPassRan`.
    package func safetyPassRan() async {
        send(.safetyPassRan)
    }
}

/// What asked the headless role to stop (backbone 3.3, PN 1.2.4).
package enum StopRequest: Sendable, Equatable {
    /// launchd's `SIGTERM` (an update, a logout, `bootout`).
    case sigterm
    /// AppKit's own termination request (`applicationShouldTerminate`).
    case applicationTermination
}

/// Requests to quit Fabric that reached the headless role instead of the app (a script's, the Dock's or Activity
/// Monitor's `quit`: both roles share the bundle identifier), passed on to the app as `quitRequested` by a child of the
/// agent's main task (`AgentMain`).
package final class QuitRelayFeed: Sendable {
    /// The stream the relay reads.
    package let requests: TrackedStream<QuitRelayRequest>
    /// Feeds `requests`.
    private let continuation: TrackedStream<QuitRelayRequest>.Continuation
    /// How many requests were added.
    private let sent = Mutex(0)

    /// An empty feed.
    package init() {
        let pair = TrackedStream<QuitRelayRequest>.makeStream(bufferingPolicy: .bufferingNewest(1))
        requests = pair.stream
        continuation = pair.continuation
    }

    /// How many requests to quit Fabric were passed on so far (diagnostics and tests).
    package var passedOn: Int {
        sent.withLock { $0 }
    }

    /// Adds a request to quit Fabric.
    package func send() {
        sent.withLock { $0 += 1 }
        continuation.yield(.quitFabric)
    }
}

/// What the headless role passes on to the app.
package enum QuitRelayRequest: Sendable, Equatable {
    /// Quit Fabric, as its Quit menu item does.
    case quitFabric
}

/// Activations the delegate receives (a Finder or Dock open of the bundle, a URL open), handed to the relay's cold path
/// by a child of the agent's main task (PN 1.8.7).
package final class ActivationFeed: Sendable {
    /// The stream the relay's forwarder reads.
    package let targets: TrackedStream<ActivationTarget>
    /// Feeds `targets`.
    private let continuation: TrackedStream<ActivationTarget>.Continuation

    /// An empty feed.
    package init() {
        let pair = TrackedStream<ActivationTarget>.makeStream(bufferingPolicy: .unbounded)
        targets = pair.stream
        continuation = pair.continuation
    }

    /// Adds `target`.
    package func send(_ target: ActivationTarget) {
        continuation.yield(target)
    }

    /// The target of an opened URL: its destination when it is a valid `x-fabric-open:` URL, otherwise the UI's last
    /// state (a `matrix:` link or a sign-in callback reaching the headless role still brings the UI forward, which then
    /// handles it).
    package static func target(of url: URL) -> ActivationTarget {
        guard let destination = try? ActivationURL(parsing: url.absoluteString) else {
            return .lastState
        }
        return .url(destination)
    }
}

/// The 5-second bound of a stop (backbone 3.3, PN 1.2.4): once the first stop request arrives, whatever the stop is
/// still doing 5 s of awake time later, the process ends, so launchd's escalation and the app's yield never wait
/// longer. The app sends no `SIGKILL` on this path (C11), so this bound alone ends a hung agent; the role therefore
/// arms it before composition (`guarding(_:in:_:)`), and a request that arrives while the stores open counts from its
/// arrival. The bound runs on the role's clock (`AgentLaunchOptions.time`), so a test drives it with a manual clock
/// and a recording exit; production ends the process with `_exit(0)` (`ImmediateProcessExit`). A stopped (`SIGSTOP`)
/// agent handles the signal only when continued, and the suspending clock does not count machine sleep, so no timeout
/// takes ownership from a live holder (C11).
///
/// ```swift
/// let bound = StopBound(time: options.time, exit: ImmediateProcessExit())
/// let status = await bound.guarding(events.stopRequests, in: options.time.activity) {
///     await composition.run(system)
/// }
/// ```
package struct StopBound: Sendable {
    /// How long the stop may take before the process exits regardless.
    package static let duration: Duration = .seconds(5)

    /// The awake clock the bound counts on.
    private let clock: OpenedClock
    /// Ends the process.
    private let exit: any ProcessExit

    /// A bound counting on `time`'s suspending clock and ending the process through `exit`.
    package init(time: TimeSource, exit: any ProcessExit) {
        clock = OpenedClock.suspending(of: time)
        self.exit = exit
    }

    /// Waits for the first of `requests`, then `duration`, then ends the process; returns without ending it when the
    /// stream ends or the task is cancelled first (the lifecycle ended the process itself).
    package func run(_ requests: TrackedStream<StopRequest>) async {
        var pending = requests.makeAsyncIterator()
        guard let request = await pending.next() else {
            return
        }
        do {
            try await clock.sleep(for: Self.duration)
        } catch {
            return
        }
        Log.launch.error("the agent's stop after \(String(describing: request), privacy: .public) exceeded 5 s; exiting now")
        exit.exit()
    }

    /// Runs `work` (the role's composition and lifecycle) with the bound beside it from the first instant, so a stop
    /// request that arrives during composition starts the count at once rather than when the lifecycle begins; returns
    /// `work`'s exit status and cancels the bound, whose count then no longer matters.
    package func guarding(_ requests: TrackedStream<StopRequest>, in activity: Activity, _ work: () async -> Int32) async
        -> Int32
    {
        await withTrackedTaskGroup(in: activity, of: Void.self) { group in
            group.addTask("agent.stopBound") { await run(requests) }
            let status = await work()
            group.cancelAll()
            return status
        }
    }
}

/// How the process ends when its stop bound expires.
package protocol ProcessExit: Sendable {
    /// Ends the process (production) or records that it would have (a test).
    func exit()
}

/// `_exit(0)`: launchd's `KeepAlive` restarts the agent when it should.
package struct ImmediateProcessExit: ProcessExit {
    /// A process exit.
    package init() {}

    /// Ends the process at once, without running `atexit` handlers or flushing anything the stop did not.
    package func exit() {
        _exit(EXIT_SUCCESS)
    }
}
