import AppKit
import FabricCore
import FabricPlatform
import Foundation
import Testing

/// A test copy's stand-in person (`FABRIC_SUITE_ATTENTION`): `attended` gives the facts of someone looking at the main
/// window, `idle` those of nobody, `observed` hands every observed fact back; a switch reaches the observers at once,
/// and the acceptance driver's socket switches only a copy started with a stand-in.
@MainActor
struct SuiteAttentionTests {
    /// Attended: whatever the window and session report, the window is key and visible, the session active, the input
    /// as observed and the idle time none.
    @Test func attendedReadsAsSomeoneLooking() {
        // Arrange
        let reading = AttentionReading.standIn(SuiteAttention(.attended))
        let input = InputHistory.last(.now)

        // Act
        let facts = Self.facts(reading, window: .notAttended, session: .inactive, input: input)

        // Assert
        #expect(facts == StandInFacts(window: .keyAndVisible, session: .active, input: input, idle: .zero))
    }

    /// Idle: the window is not attended even when it is key and visible, the session is as observed, input in the window
    /// counts as none and the idle time is a day.
    @Test func idleReadsAsNobodyThere() {
        // Arrange
        let reading = AttentionReading.standIn(SuiteAttention(.idle))

        // Act
        let active = Self.facts(reading, window: .keyAndVisible, session: .active, input: .last(.now))
        let locked = Self.facts(reading, window: .keyAndVisible, session: .inactive, input: .none)

        // Assert
        #expect(active == StandInFacts(window: .notAttended, session: .active, input: InputHistory.none, idle: IdleReading.ceiling))
        #expect(locked.session == .inactive)
    }

    /// Observed: every fact and the idle source are the ones observed.
    @Test func observedHandsEveryFactBack() {
        // Arrange
        let input = InputHistory.last(.now)

        // Act
        let attended = Self.facts(.observed, window: .keyAndVisible, session: .active, input: input)
        let away = Self.facts(.observed, window: .notAttended, session: .inactive, input: .none)

        // Assert
        #expect(attended == StandInFacts(window: .keyAndVisible, session: .active, input: input, idle: Self.observedIdle))
        #expect(away == StandInFacts(window: .notAttended, session: .inactive, input: InputHistory.none, idle: Self.observedIdle))
    }

    /// Each switch changes what the stand-in reads and tells every observer once, in order; switching to the value it
    /// already has tells nobody.
    @Test func eachSwitchChangesTheReadingAndTellsTheObservers() {
        // Arrange
        let standIn = SuiteAttention(.attended)
        var told: [String] = []
        standIn.observe { told.append("first \($0.rawValue)") }
        standIn.observe { told.append("second \($0.rawValue)") }

        // Act
        standIn.set(.attended)
        let unchanged = told
        standIn.set(.idle)
        let idle = (standIn.attendance, standIn.idleNow(), AttentionReading.standIn(standIn).window(observed: .keyAndVisible))
        standIn.set(.attended)
        let attended = (standIn.attendance, standIn.idleNow(), AttentionReading.standIn(standIn).window(observed: .notAttended))

        // Assert
        #expect(unchanged == [])
        #expect(idle == (.idle, IdleReading.ceiling, .notAttended))
        #expect(attended == (.attended, .zero, .keyAndVisible))
        #expect(told == ["first idle", "second idle", "first attended", "second attended"])
    }

    /// The driver's `attention` command switches the stand-in and prints its value, or only prints it without a value;
    /// it refuses an unknown value and, in a copy started without a stand-in, any request at all.
    @Test func theDriverSocketSwitchesOnlyAStandIn() {
        // Arrange
        let pid = ProcessInfo.processInfo.processIdentifier
        let standIn = SuiteAttention(.attended)
        let answer = { (argv: [String], reading: AttentionReading) in
            SuiteDriverCommands.answer(argv, pid: pid, application: NSApplication.shared, attention: reading).answer
        }

        // Act
        let toIdle = answer(["attention", "\(pid)", "idle"], .standIn(standIn))
        let afterIdle = standIn.attendance
        let read = answer(["attention", "\(pid)"], .standIn(standIn))
        let unknown = answer(["attention", "\(pid)", "away"], .standIn(standIn))
        let afterUnknown = standIn.attendance
        let observed = answer(["attention", "\(pid)", "attended"], .observed)

        // Assert
        #expect(toIdle.status == 0 && toIdle.out == "idle\n")
        #expect(afterIdle == .idle)
        #expect(read.status == 0 && read.out == "idle\n")
        #expect(unknown.status == 64 && afterUnknown == .idle)
        #expect(observed.status == 64 && observed.err.contains("FABRIC_SUITE_ATTENTION"))
    }

    /// The idle time the observed source in these tests reports.
    static let observedIdle: Duration = .seconds(42)

    /// What `reading` makes of the observed facts.
    static func facts(_ reading: AttentionReading, window: WindowAttention, session: SessionAttention, input: InputHistory) -> StandInFacts {
        StandInFacts(
            window: reading.window(observed: window), session: reading.session(observed: session), input: reading.lastInput(observed: input),
            idle: reading.inputIdle(observed: FixedIdle(idle: observedIdle)).idleNow())
    }
}

/// The facts a reading gives.
struct StandInFacts: Equatable {
    /// The window's attention.
    let window: WindowAttention
    /// The session's.
    let session: SessionAttention
    /// The last input in the window.
    let input: InputHistory
    /// The idle time of the input idle source.
    let idle: Duration
}

/// An idle source that always reports `idle`.
private struct FixedIdle: InputIdleSource {
    /// The reading.
    let idle: Duration

    /// `idle`.
    func idleNow() -> Duration {
        idle
    }
}
