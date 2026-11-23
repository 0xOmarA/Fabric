package import AppKit
package import FabricCore
package import FabricRuntime
internal import FabricNet
internal import Network
internal import Synchronization
internal import os

/// The runtime's operating-system events (PN 1.3.6) from `NSWorkspace`'s notifications, the screen-lock
/// distributed notes and the process's one `NWPathMonitor`.
///
/// It observes from its creation until it is released; every source delivers onto one serial queue, so events reach
/// every subscriber in arrival order and also in a process whose main thread runs no run loop. Each subscriber
/// first receives the latest path status (the monitor reports the current path once, when it starts, and a later
/// subscriber must not miss it), then every later event; releasing the source removes its observers, cancels the
/// monitor and ends every stream. Session changes are combined by `SessionPresence`, path updates read by
/// `PathStatusReading` and reported only when the status changes. Every callback runs inside an `autoreleasepool`
/// (backbone 6.4).
///
/// | Source | Event |
/// |---|---|
/// | `willSleepNotification`, `didWakeNotification` | `willSleep`, `didWake` |
/// | `screensDidSleepNotification`, `screensDidWakeNotification` | `displaysAsleep`, `displaysAwake` |
/// | `sessionDidResignActiveNotification`, `sessionDidBecomeActiveNotification`, screen lock and unlock | `sessionInactive`, `sessionActive` |
/// | `NWPathMonitor` | `path(_:)` |
/// | a test copy's runner notes (`SuiteSystemEvents`, suite bundles only) | `willSleep`, `didWake`, the path lost and restored |
///
/// ```swift
/// let events = WorkspaceSystemEvents()
/// for await event in events.events() { runtime.systemEvent(event) }
/// ```
package final class WorkspaceSystemEvents: SystemEvents, HistoryFetchNetwork {
    /// The subscribers and the state events are computed from.
    private let hub: SystemEventHub
    /// The connection's cost the path monitor last reported, for the history sync.
    private let networkCost: NetworkCostBox
    /// The observers of the notification centers, removed at release.
    private let observers: Mutex<[ObserverRegistration]>
    /// The process's one path monitor.
    private let monitor: NWPathMonitor

    /// A source observing `sources` (the workspace and the system's lock notes by default) and the network path.
    package init(sources: SystemEventSources = .system) {
        let queue = DispatchQueue(label: "app.fabric.platform.system-events")
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        let hub = SystemEventHub()
        observers = Mutex(Self.observe(sources, on: operations) { change in queue.async { hub.receive(change) } })
        monitor = NWPathMonitor()
        let networkCost = NetworkCostBox()
        monitor.pathUpdateHandler = { path in
            autoreleasepool {
                networkCost.set(Self.cost(constrained: path.isConstrained, expensive: path.isExpensive))
                hub.receive(.path(PathStatusReading(status: path.status, interfaces: path.availableInterfaces.map(\.name))))
            }
        }
        self.networkCost = networkCost
        self.hub = hub
        monitor.start(queue: queue)
    }

    /// Removes the observers, cancels the monitor and ends every subscriber's stream.
    deinit {
        monitor.cancel()
        observers.withLock { registrations in
            for registration in registrations {
                registration.remove()
            }
            registrations = []
        }
        hub.finish()
    }

    /// The connection's cost for the history sync: limited while the current path is in Low Data Mode (`isConstrained`) or
    /// expensive (`isExpensive`: cellular, a phone's hotspot), normal otherwise and before the monitor's first update.
    package func cost() -> NetworkCost {
        networkCost.get()
    }

    /// The cost of a path that is `constrained` (Low Data Mode) or `expensive`.
    package static func cost(constrained: Bool, expensive: Bool) -> NetworkCost {
        constrained || expensive ? .limited : .normal
    }

    /// The latest path status, if the monitor has reported one, then every later event in arrival order.
    package func events() -> TrackedStream<SystemEvent> {
        hub.subscribe()
    }

    /// Registers an observer for every notification of `sources`, delivering on `queue`.
    private static func observe(
        _ sources: SystemEventSources, on queue: OperationQueue, deliver: @escaping @Sendable (ObservedChange) -> Void
    ) -> [ObserverRegistration] {
        let workspace: [(Notification.Name, ObservedChange)] = [
            (NSWorkspace.willSleepNotification, .event(.willSleep)),
            (NSWorkspace.didWakeNotification, .event(.didWake)),
            (NSWorkspace.screensDidSleepNotification, .event(.displaysAsleep)),
            (NSWorkspace.screensDidWakeNotification, .event(.displaysAwake)),
            (NSWorkspace.sessionDidResignActiveNotification, .session(.switchedAway)),
            (NSWorkspace.sessionDidBecomeActiveNotification, .session(.switchedBack)),
        ]
        let lock: [(Notification.Name, ObservedChange)] = [
            (sources.screenLocked, .session(.screenLocked)),
            (sources.screenUnlocked, .session(.screenUnlocked)),
        ]
        let workspaceObservers = workspace.map { name, change in
            ObserverRegistration(
                center: .local(sources.workspace),
                token: sources.workspace.addObserver(forName: name, object: nil, queue: queue) { _ in
                    autoreleasepool { deliver(change) }
                })
        }
        let suite: [(Notification.Name, ObservedChange)] = SuiteSystemEvents.Note.allCases.compactMap { note in
            sources.suite.name(note).map { ($0, ObservedChange(suite: note)) }
        }
        let distributedObservers = (lock + suite).map { name, change in
            ObserverRegistration(
                center: .distributed(sources.distributed),
                token: sources.distributed.addObserver(forName: name, object: nil, queue: queue) { _ in
                    autoreleasepool { deliver(change) }
                })
        }
        return workspaceObservers + distributedObservers
    }
}

/// Where `WorkspaceSystemEvents` observes: the workspace's notification center and the distributed center with the
/// screen-lock notes. Tests pass a private center and notes of their own, so nothing they post reaches another
/// process's idea of the screen lock.
package struct SystemEventSources: Sendable {
    /// The center that posts `NSWorkspace`'s notifications.
    package let workspace: NotificationCenter
    /// The center that posts the screen-lock notes.
    package let distributed: DistributedNotificationCenter
    /// The note posted when the screen locks.
    package let screenLocked: Notification.Name
    /// The note posted when the screen unlocks.
    package let screenUnlocked: Notification.Name
    /// A test copy's stand-ins for sleep, wake and the network path, posted on `distributed`; none in production.
    package let suite: SuiteSystemEvents

    /// Sources from their parts.
    package init(
        workspace: NotificationCenter, distributed: DistributedNotificationCenter, screenLocked: Notification.Name, screenUnlocked: Notification.Name,
        suite: SuiteSystemEvents = .none
    ) {
        self.workspace = workspace
        self.distributed = distributed
        self.screenLocked = screenLocked
        self.screenUnlocked = screenUnlocked
        self.suite = suite
    }

    /// These sources and a test copy's stand-ins `suite`.
    package func adding(_ suite: SuiteSystemEvents) -> SystemEventSources {
        SystemEventSources(workspace: workspace, distributed: distributed, screenLocked: screenLocked, screenUnlocked: screenUnlocked, suite: suite)
    }

    /// The real sources: `NSWorkspace.shared.notificationCenter` and the system's `com.apple.screenIsLocked` and
    /// `com.apple.screenIsUnlocked` notes.
    package static var system: SystemEventSources {
        SystemEventSources(
            workspace: NSWorkspace.shared.notificationCenter, distributed: .default(),
            screenLocked: Notification.Name("com.apple.screenIsLocked"), screenUnlocked: Notification.Name("com.apple.screenIsUnlocked"))
    }
}

/// The subscribers of `WorkspaceSystemEvents` and the state its events are computed from, shared with the
/// observers' callbacks. Each subscriber reads a `TrackedStream`, so the runtime's loop over the events is a tracked wait
/// (backbone 3.7) and an event the callbacks yield counts it busy before it runs.
final class SystemEventHub: Sendable {
    /// Subscribers, the session state and the last path status.
    private let state = Mutex(SystemEventState())

    /// A stream that first yields the latest path status, if any, then every later event.
    func subscribe() -> TrackedStream<SystemEvent> {
        let pair = TrackedStream<SystemEvent>.makeStream(bufferingPolicy: .unbounded)
        let continuation = pair.continuation
        let id = state.withLock { state in
            let id = state.nextSubscriber
            state.nextSubscriber &+= 1
            state.subscribers[id] = continuation
            if let path = state.path {
                continuation.yield(.path(path))
            }
            return id
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
        }
        return pair.stream
    }

    /// Applies one observed change and publishes the event it produces, if any.
    func receive(_ change: ObservedChange) {
        state.withLock { state in
            guard let event = state.event(for: change) else {
                return
            }
            for subscriber in state.subscribers.values {
                subscriber.yield(event)
            }
        }
    }

    /// Ends every stream. The streams end outside the lock: each one's termination handler takes it to remove itself.
    func finish() {
        let subscribers = state.withLock { state in
            let subscribers = Array(state.subscribers.values)
            state.subscribers = [:]
            return subscribers
        }
        for subscriber in subscribers {
            subscriber.finish()
        }
    }
}

/// The subscribers and the state the events are computed from.
package struct SystemEventState: Sendable {
    /// The live streams by subscription number.
    var subscribers: [Int: TrackedStream<SystemEvent>.Continuation] = [:]
    /// A state with no subscriber, no session change and no path reported yet.
    package init() {}
    /// The next subscription number.
    var nextSubscriber = 0
    /// The combined session state.
    var session = SessionPresence()
    /// The last reported path status; none before the monitor's first update.
    var path: PathStatus?
    /// The primary interface of the last satisfied path reported, which a test copy's restored path goes through.
    var lastInterface: PrimaryInterface?

    /// The event `change` produces: workspace events always, session events when the combined answer changes,
    /// path events when the status changes.
    package mutating func event(for change: ObservedChange) -> SystemEvent? {
        switch change {
        case .event(let event):
            return event
        case .session(let change):
            return session.apply(change)
        case .path(.satisfiedWithoutInterface):
            Log.platform.notice("the network path is satisfied but lists no interface; its status is not reported")
            return nil
        case .path(.report(let status)):
            guard status != path else {
                return nil
            }
            path = status
            if case .satisfied(let interface) = status {
                lastInterface = interface
            }
            return .path(status)
        case .pathRestored:
            guard path == .unsatisfied, let interface = lastInterface else {
                return nil
            }
            path = .satisfied(interface)
            return .path(.satisfied(interface))
        }
    }
}

/// One change a source observed.
package enum ObservedChange: Sendable {
    /// A workspace notification that maps to one event.
    case event(SystemEvent)
    /// A change of the session's state.
    case session(SessionChange)
    /// A path monitor update.
    case path(PathStatusReading)
    /// A test copy's stand-in for the network coming back: the path satisfied through the last primary interface, only
    /// while it is unsatisfied.
    case pathRestored

    /// The change a test copy's runner note stands for.
    package init(suite note: SuiteSystemEvents.Note) {
        switch note {
        case .willSleep: self = .event(.willSleep)
        case .didWake: self = .event(.didWake)
        case .pathLost: self = .path(.report(.unsatisfied))
        case .pathRestored: self = .pathRestored
        }
    }
}

/// One registered observer and the center it is registered with.
struct ObserverRegistration {
    /// The center.
    let center: ObservedCenter
    /// The token `addObserver(forName:object:queue:using:)` returned.
    let token: any NSObjectProtocol

    /// Removes the observer from its center.
    func remove() {
        switch center {
        case .local(let center): center.removeObserver(token)
        case .distributed(let center): center.removeObserver(token)
        }
    }
}

/// The center an observer is registered with.
enum ObservedCenter {
    /// An in-process center.
    case local(NotificationCenter)
    /// The distributed center.
    case distributed(DistributedNotificationCenter)
}

/// The last connection cost the path monitor reported, shared by its update handler and the history sync's reads.
private final class NetworkCostBox: Sendable {
    /// The cost.
    private let value = Mutex(NetworkCost.normal)

    /// The cost now.
    func get() -> NetworkCost {
        value.withLock { $0 }
    }

    /// Records `cost`.
    func set(_ cost: NetworkCost) {
        value.withLock { $0 = cost }
    }
}
