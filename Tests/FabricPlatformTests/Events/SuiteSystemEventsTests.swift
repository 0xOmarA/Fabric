import AppKit
import FabricNet
import FabricPlatform
import FabricRuntime
import Foundation
import Testing

/// A test copy's stand-ins for the Mac's sleep, wake and network path (`FABRIC_SUITE_SYSTEM_EVENTS`,
/// `SuiteSystemEvents`): the runner's notes under the run's prefix reach the runtime as the system's own events would,
/// a lost path comes back through the interface the monitor last named, and nothing else is a prefix. Notes are posted
/// under names of the test's own, so nothing reaches another process.
struct SuiteSystemEventsTests {
    /// A prefix of this test's own.
    static func prefix() -> String {
        "app.fabric.test.events." + UUID().uuidString.lowercased()
    }

    /// The runner's sleep and wake notes reach a subscriber as `willSleep` and `didWake`, each in turn.
    @Test func sleepAndWakeNotesArriveAsTheSystemsEvents() async throws {
        // Arrange
        let suite = SuiteSystemEvents(Self.prefix())
        let sources = SystemEventFixture.sources().adding(suite)
        let events = WorkspaceSystemEvents(sources: sources)
        let stream = events.events()
        _ = await StreamCollection.collect(1, from: stream)

        // Act
        sources.distributed.postNotificationName(try #require(suite.name(.willSleep)), object: nil, userInfo: nil, deliverImmediately: true)
        let asleep = await StreamCollection.collect(1, from: stream, where: SystemEventFixture.isNotPath)
        sources.distributed.postNotificationName(try #require(suite.name(.didWake)), object: nil, userInfo: nil, deliverImmediately: true)
        let awake = await StreamCollection.collect(1, from: stream, where: SystemEventFixture.isNotPath)

        // Assert
        #expect(asleep + awake == [.willSleep, .didWake])
    }

    /// A lost path is reported unsatisfied, and restored through the primary interface the monitor last reported; a
    /// restore while the path is not lost reports nothing, and the monitor's next report of the same path neither.
    @Test func lostPathComesBackThroughTheLastInterface() {
        // Arrange
        var state = SystemEventState()
        let wifi = PrimaryInterface(name: "en0")

        // Act
        let reported = [
            state.event(for: .path(.report(.satisfied(wifi)))), state.event(for: ObservedChange(suite: .pathRestored)),
            state.event(for: ObservedChange(suite: .pathLost)), state.event(for: ObservedChange(suite: .pathRestored)),
            state.event(for: ObservedChange(suite: .pathRestored)), state.event(for: .path(.report(.satisfied(wifi)))),
        ]

        // Assert
        #expect(reported == [.path(.satisfied(wifi)), nil, .path(.unsatisfied), .path(.satisfied(wifi)), nil, nil])
    }

    /// Before the monitor named any interface a restore has nothing to go through and reports nothing.
    @Test func restoreWithoutAnInterfaceReportsNothing() {
        // Arrange
        var state = SystemEventState()

        // Act
        let reported = [state.event(for: ObservedChange(suite: .pathLost)), state.event(for: ObservedChange(suite: .pathRestored))]

        // Assert
        #expect(reported == [.path(.unsatisfied), nil])
    }

    /// Only a prefix of the test namespace made of letters, digits, dots and dashes is taken; the system's sources
    /// carry none.
    @Test func onlyATestNamespacePrefixIsTaken() {
        // Arrange
        let taken = ["app.fabric.test.events.run-3", "app.fabric.test.A1"]
        let refused: [String?] = [nil, "", "app.fabric.test.", "app.fabric.test.run.", "app.fabric.mac.events", "com.apple.screenIsLocked",
                                  "app.fabric.test.run 3", "app.fabric.test.run/3", "app.fabric.test.ünï"]

        // Act
        let read = taken.map { SuiteSystemEvents($0) }
        let none = refused.map { SuiteSystemEvents($0) }

        // Assert
        #expect(read == taken.map { .notes(prefix: $0) })
        #expect(none == refused.map { _ in .none })
        #expect(SystemEventSources.system.suite == .none)
        #expect(SuiteSystemEvents.none.name(.didWake) == nil)
        #expect(SuiteSystemEvents("app.fabric.test.run").name(.pathLost) == Notification.Name("app.fabric.test.run.pathLost"))
    }
}
