import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The `advanceClock` line with `untilOutside` (PN 4.4; ES 1.13.8) on a host composed as `FabricHost` composes it, one
/// output for its answers and its `signal` events: the line stops the advance at the wake that posted a signal because
/// it counts the `signal` events that output wrote, which `HostAdvanceAloneTests` replaces with a closure of its own.
@Suite(.scratchDirectory)
struct HostAdvanceAloneLineTests {
    /// A task of a relaying agent host posts a signal at its wake 2 s in and sleeps 5 s more: asked to advance 10 s
    /// until outside, the host answers that it advanced 2 s, having written one `signal` event, and the task's second
    /// wake has not come.
    @Test func advanceAloneLineStopsAtTheWakeThatPostedASignal() async throws {
        // Arrange
        let rig = try MemberRig(named: "advance-alone-signal")
        let started = try await rig.start(.agent, as: ProcessIdentity(pid: 90_041, instance: .drawn()))
        let run = started.time.activity.root("test.member") { await started.member.run() }
        let signals = started.member.environment.platformSignals
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let clock = OpenedClock.continuous(of: started.time.timeSource)
        let wakes = Mutex(0)
        let poster = started.time.activity.root("test.poster") {
            try? await clock.sleep(for: .seconds(2))
            wakes.withLock { $0 += 1 }
            signals.post(.storeCommitted(account))
            try? await clock.sleep(for: .seconds(5))
            wakes.withLock { $0 += 1 }
        }

        // Act
        let answer = await started.send("advanceClock", ["milliseconds": 10_000, "untilOutside": true])
        let posted = started.lines.events(named: "signal").count
        let woken = wakes.withLock { $0 }
        poster.cancel()
        await poster.value
        await started.member.quit()
        _ = await run.value

        // Assert
        #expect(answer[member: "result"][member: "advanced"] == 2_000)
        #expect(answer[member: "result"][member: "continuous"] == 2_000)
        #expect(posted == 1)
        #expect(woken == 1)
    }
}
