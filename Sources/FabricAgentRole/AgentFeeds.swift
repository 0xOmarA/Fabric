internal import FabricCore
internal import FabricNotify
package import FabricRuntime
package import Foundation
internal import os

/// The lifecycle's events, gathered from every source into one ordered stream (`AgentLifecycle.run`): the process
/// signals, `SIGTERM`, AppKit's termination requests and the bundle's `Info.plist` on disk.
package final class AgentEventFeed: Sendable {
    /// The stream the lifecycle reads.
    package let events: AsyncStream<AgentEvent>
    /// Feeds `events`.
    private let continuation: AsyncStream<AgentEvent>.Continuation

    /// An empty feed.
    package init() {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self, bufferingPolicy: .unbounded)
    }

    /// Adds `event`.
    package func send(_ event: AgentEvent) {
        continuation.yield(event)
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

/// Activations the delegate receives (a Finder or Dock open of the bundle, a URL open), handed to the relay's cold path
/// by a child of the agent's main task (PN 1.8.7).
package final class ActivationFeed: Sendable {
    /// The stream the relay's forwarder reads.
    package let targets: AsyncStream<ActivationTarget>
    /// Feeds `targets`.
    private let continuation: AsyncStream<ActivationTarget>.Continuation

    /// An empty feed.
    package init() {
        (targets, continuation) = AsyncStream.makeStream(of: ActivationTarget.self, bufferingPolicy: .unbounded)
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

/// `SIGTERM` as a lifecycle event (backbone 3.3, PN 1.2.4): a `DispatchSource` signal source on a dedicated queue, its
/// handler inside an `autoreleasepool` as every callback of the headless role must (backbone 6.4). The handler also arms
/// the 5-second bound: whatever the stop is still doing then, the process calls `_exit(0)`, so launchd's escalation and
/// the app's yield never wait longer. A stopped (`SIGSTOP`) agent handles the signal only when continued, so no timeout
/// takes ownership from a live holder (C11).
package final class TerminationSignal: Sendable {
    /// How long the stop may take before the process exits regardless.
    package static let stopBound: DispatchTimeInterval = .seconds(5)

    /// The signal source, kept for the life of the process.
    private let source: any DispatchSourceSignal

    /// Installs the source: `SIGTERM`'s default action is replaced by `feed.send(.terminate)`.
    package init(feed: AgentEventFeed) {
        let queue = DispatchQueue(label: "app.fabric.agent.signals")
        signal(SIGTERM, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        source.setEventHandler {
            autoreleasepool {
                Log.launch.notice("SIGTERM received; the agent stops")
                feed.send(.terminate)
                Self.armStopBound(on: queue)
            }
        }
        source.resume()
    }

    /// Ends the process `stopBound` from now, whatever the stop is still doing then (also armed by AppKit's own
    /// termination request).
    package static func armStopBound(on queue: DispatchQueue = .global()) {
        queue.asyncAfter(deadline: .now() + stopBound) {
            Log.launch.error("the agent's stop exceeded 5 s; exiting now")
            _exit(EXIT_SUCCESS)
        }
    }
}
