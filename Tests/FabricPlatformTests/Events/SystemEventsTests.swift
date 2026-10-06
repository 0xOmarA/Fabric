import AppKit
import FabricCore
import FabricNet
import FabricPlatform
import FabricRuntime
import Network
import Testing

/// The runtime's operating-system events (PN 1.3.6, CR-W3-3): workspace notifications map to their events in
/// arrival order, the session is reported inactive while switched away or locked and active only when both clear,
/// a satisfied path carries its primary interface, and a stream starts with the current path status. Workspace
/// notifications are posted on a private center and lock notes under names of the test's own, so nothing reaches
/// another process.
struct SystemEventsTests {
    /// Sleep, wake and display notifications reach a subscriber as their events, in the order they were posted,
    /// after the path status the stream starts with.
    @Test func workspaceNotificationsArriveAsEventsInOrder() async {
        // Arrange
        let sources = SystemEventFixture.sources()
        let events = WorkspaceSystemEvents(sources: sources)
        let stream = events.events()
        let first = await StreamCollection.collect(1, from: stream)
        let names = [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.screensDidWakeNotification,
        ]

        // Act
        for name in names {
            sources.workspace.post(name: name, object: nil)
        }
        let later = await StreamCollection.collect(4, from: stream, where: SystemEventFixture.isNotPath)

        // Assert
        #expect(first.count == 1 && SystemEventFixture.isPath(first[0]))
        #expect(later == [.willSleep, .didWake, .displaysAsleep, .displaysAwake])
    }

    /// Switching away and back, and locking and unlocking, each make the session inactive and then active again.
    @Test func sessionSwitchAndScreenLockReportInactiveThenActive() async {
        // Arrange
        let sources = SystemEventFixture.sources()
        let events = WorkspaceSystemEvents(sources: sources)
        let stream = events.events()
        _ = await StreamCollection.collect(1, from: stream)

        // Act
        sources.workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        let away = await StreamCollection.collect(1, from: stream, where: SystemEventFixture.isNotPath)
        sources.workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let back = await StreamCollection.collect(1, from: stream, where: SystemEventFixture.isNotPath)
        sources.distributed.postNotificationName(sources.screenLocked, object: nil, userInfo: nil, deliverImmediately: true)
        let locked = await StreamCollection.collect(1, from: stream, where: SystemEventFixture.isNotPath)
        sources.distributed.postNotificationName(sources.screenUnlocked, object: nil, userInfo: nil, deliverImmediately: true)
        let unlocked = await StreamCollection.collect(1, from: stream, where: SystemEventFixture.isNotPath)

        // Assert
        #expect(away + back + locked + unlocked == [.sessionInactive, .sessionActive, .sessionInactive, .sessionActive])
    }

    /// The combined session state: a lock while switched away and an unlock before switching back change nothing;
    /// only the return to an unlocked session in front reports `sessionActive`.
    @Test func sessionPresenceCombinesSwitchAndLock() {
        // Arrange
        var presence = SessionPresence()
        let changes: [SessionChange] = [.switchedAway, .screenLocked, .screenUnlocked, .switchedBack, .screenLocked, .switchedAway, .switchedBack, .screenUnlocked]

        // Act
        let events = changes.map { presence.apply($0) }

        // Assert
        #expect(events == [.sessionInactive, nil, nil, .sessionActive, .sessionInactive, nil, nil, .sessionActive])
    }

    /// A satisfied path names its first interface, unsatisfied and requires-connection read as unsatisfied, and a
    /// satisfied path without interfaces is not reported.
    @Test func pathReadingCarriesThePrimaryInterface() {
        // Arrange
        let cases: [(NWPath.Status, [String])] = [(.satisfied, ["en0", "utun3"]), (.satisfied, ["utun3", "en0"]), (.unsatisfied, ["en0"]), (.requiresConnection, []), (.satisfied, [])]

        // Act
        let readings = cases.map { PathStatusReading(status: $0.0, interfaces: $0.1) }

        // Assert
        #expect(
            readings == [
                .report(.satisfied(PrimaryInterface(name: "en0"))), .report(.satisfied(PrimaryInterface(name: "utun3"))), .report(.unsatisfied),
                .report(.unsatisfied), .satisfiedWithoutInterface,
            ])
    }

    /// The first event of a stream is the path status an independent path monitor reads now, and a second subscriber
    /// receives the same status at once.
    @Test func eventsBeginWithTheCurrentPathStatus() async {
        // Arrange
        let events = WorkspaceSystemEvents(sources: SystemEventFixture.sources())
        let expected = await SystemEventFixture.currentPath()

        // Act
        let first = await StreamCollection.collect(1, from: events.events())
        let second = await StreamCollection.collect(1, from: events.events())

        // Assert
        #expect(first == expected.map { [.path($0)] })
        #expect(second == first)
    }

    /// The system idle reading converts to a duration: negative and not-a-number readings are no idle time, readings
    /// above a day are a day, and the live reading lies within those bounds.
    @Test func inputIdleReadingIsBoundedAndNonNegative() {
        // Arrange
        let readings: [Double] = [-3, .nan, 0, 1.5, 172_800, .infinity]

        // Act
        let durations = readings.map(IdleReading.duration(seconds:))
        let live = SystemInputIdle().idleNow()

        // Assert
        #expect(durations == [.zero, .zero, .zero, .milliseconds(1_500), IdleReading.ceiling, IdleReading.ceiling])
        #expect(live >= .zero && live <= IdleReading.ceiling)
    }
}

/// Sources and readings of the system events tests.
enum SystemEventFixture {
    /// A private workspace center and lock notes under names of this test's own.
    static func sources() -> SystemEventSources {
        let suffix = UUID().uuidString
        return SystemEventSources(
            workspace: NotificationCenter(), distributed: .default(), screenLocked: Notification.Name("app.fabric.test.locked." + suffix),
            screenUnlocked: Notification.Name("app.fabric.test.unlocked." + suffix))
    }

    /// Whether an event is a path event.
    static func isPath(_ event: SystemEvent) -> Bool {
        if case .path = event {
            return true
        }
        return false
    }

    /// Whether an event is not a path event (a path change during a test is not part of what it checks).
    @Sendable static func isNotPath(_ event: SystemEvent) -> Bool {
        !isPath(event)
    }

    /// The status a fresh path monitor reports first, or none when the reading has no interface to name.
    static func currentPath() async -> PathStatus? {
        let monitor = NWPathMonitor()
        let stream = AsyncStream<PathStatusReading> { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(PathStatusReading(status: path.status, interfaces: path.availableInterfaces.map(\.name)))
            }
            monitor.start(queue: DispatchQueue(label: "app.fabric.test.path"))
        }
        let readings = await StreamCollection.collect(1, from: stream)
        monitor.cancel()
        guard case .report(let status) = readings.first else {
            return nil
        }
        return status
    }
}
