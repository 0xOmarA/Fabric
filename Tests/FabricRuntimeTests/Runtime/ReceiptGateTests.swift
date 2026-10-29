import FabricCore
import FabricRuntime
import FabricTestTime
import Testing

/// PN-T7 (C5, attack R1-B2): the receipt gate turns raw attention facts into receipts only when the window is key,
/// the session active and awake, system-wide input happened within 120 s and the row was visible for 1 s; own events
/// are never targets, thread rows count only in the thread view, the driver's timer receipts a row 1 s after it
/// became visible without any new fact, input outside Fabric restores receipts within 5 s, and the read marker never
/// moves backwards.
@MainActor
struct ReceiptGateTests {
    /// The table of facts, idle readings and clock readings of PN-T7: only the attentive, dwelled cases produce
    /// `seen`, and the receipt names the newest seen row not sent by the user, in the timeline it was shown in.
    @Test func receiptGateRequiresAttentionAndVisibility() {
        // Arrange
        let scene = AttentionScene(now: ContinuousClock.now)
        let dwelled = [scene.row("$older", visibleFor: 3), scene.row("$newer", visibleFor: 2)]
        let cases: [(String, AttentionFacts)] = [
            ("attentive", scene.facts(rows: dwelled)),
            ("window not key", scene.facts(rows: dwelled, window: .notAttended)),
            ("session locked or displays asleep", scene.facts(rows: dwelled, session: .inactive)),
            ("idle for 121 s", scene.facts(rows: dwelled, inputAgo: 121)),
            ("visible for half a second", scene.facts(rows: [scene.row("$fresh", visibleFor: 0.5)])),
            ("newest row is the user's own", scene.facts(rows: dwelled + [scene.row("$mine", visibleFor: 2, by: .ownEvent)])),
            ("thread view", scene.facts(rows: dwelled, thread: .thread(root: try! EventId("$root")))),
            ("no timeline", .app(AppAttention(window: .keyAndVisible, session: .active, lastInput: .last(scene.now), timeline: .none))),
            ("agent", .none),
        ]

        // Act
        let outcomes = cases.map { name, facts -> String in
            guard case .event(let target) = ReceiptGate.evaluate(facts, at: scene.now).target else {
                return "\(name): none"
            }
            let thread: String =
                switch target.thread {
                case .main: "main"
                case .thread(let root): root.rawValue
                }
            let basis: String =
                switch target.evidence.basis {
                case .seen(let proof): proof.event.event.rawValue
                case .userAction: "userAction"
                }
            return "\(name): \(target.event.event.rawValue) in \(thread) seen \(basis)"
        }

        // Assert
        #expect(
            outcomes == [
                "attentive: $newer in main seen $newer",
                "window not key: none",
                "session locked or displays asleep: none",
                "idle for 121 s: none",
                "visible for half a second: none",
                "newest row is the user's own: $newer in main seen $newer",
                "thread view: $newer in $root seen $newer",
                "no timeline: none",
                "agent: none",
            ])
    }

    /// A row that became visible while the user was attentive is receipted by the driver's own timer 1 s later, with
    /// no further fact published.
    @Test func driverReceiptsARowOneSecondAfterItBecameVisibleWithoutANewFact() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let sink = RecordingReceiptSink()
        let driver = ReceiptGateDriver(idle: SettableIdle(.seconds(1)), clock: clock, sink: sink)
        let scene = AttentionScene(now: clock.now())
        driver.factsChanged(scene.facts(rows: [scene.row("$arrived", visibleFor: 0)], inputAgo: 1))
        let run: @MainActor () async -> Void = { await driver.run() }
        let running = time.activity.root("test.receiptGate", operation: run)
        _ = await sink.waitFor(1)
        await time.settle()

        // Act
        await time.advance(by: .seconds(1))
        let decisions = await sink.waitFor(2)
        running.cancel()
        await running.value

        // Assert
        #expect(decisions[0].receipts.isEmpty)
        #expect(decisions[1].receipts.map(\.event.event.rawValue) == ["$arrived"])
    }

    /// A user idle for more than 120 s gets no receipt; the first input anywhere in the session, seen only through the
    /// idle reading and never published as a fact, receipts the visible row within 5 s.
    @Test func inputOutsideFabricRestoresReceiptsWithinFiveSeconds() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let sink = RecordingReceiptSink()
        let idle = SettableIdle(.seconds(200))
        let driver = ReceiptGateDriver(idle: idle, clock: clock, sink: sink)
        let scene = AttentionScene(now: clock.now())
        driver.factsChanged(scene.facts(rows: [scene.row("$waiting", visibleFor: 30)], inputAgo: 200))
        let run: @MainActor () async -> Void = { await driver.run() }
        let running = time.activity.root("test.receiptGate", operation: run)
        _ = await sink.waitFor(1)
        await time.settle()

        // Act
        idle.set(.zero)
        await time.advance(by: ReceiptGate.idlePoll)
        let decisions = await sink.waitFor(2)
        running.cancel()
        await running.value

        // Assert
        #expect(decisions[0].receipts.isEmpty)
        #expect(decisions[1].receipts.map(\.event.event.rawValue) == ["$waiting"])
    }

    /// The read marker moves forward with the receipt, stays put when the view scrolls back to an earlier row, and moves
    /// on to a later row shown after the marker in the same view.
    @Test func readMarkerNeverMovesBackwards() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let sink = RecordingReceiptSink()
        let driver = ReceiptGateDriver(idle: SettableIdle(.seconds(1)), clock: clock, sink: sink)
        let run: @MainActor () async -> Void = { await driver.run() }
        let running = time.activity.root("test.receiptGate", operation: run)
        let first = AttentionScene(now: clock.now())
        driver.factsChanged(first.facts(rows: [first.row("$a", visibleFor: 5), first.row("$b", visibleFor: 5)]))
        _ = await sink.waitFor(1)
        await time.advance(by: .seconds(2))
        let back = AttentionScene(now: clock.now())
        driver.factsChanged(back.facts(rows: [back.row("$a", visibleFor: 5)]))
        _ = await sink.waitFor(2)
        await time.advance(by: .seconds(2))
        let later = AttentionScene(now: clock.now())

        // Act
        driver.factsChanged(later.facts(rows: [later.row("$a", visibleFor: 5), later.row("$b", visibleFor: 5), later.row("$c", visibleFor: 5)]))
        let decisions = await sink.waitFor(3)
        running.cancel()
        await running.value

        // Assert
        #expect(decisions.map { $0.readMarkers.map(\.event.event.rawValue) } == [["$b"], [], ["$c"]])
    }

    /// PN 1.11.3 "Marked unread": a room is reported opened once each time its timeline becomes the one shown to an
    /// attending user. Showing it in a window that is not key reports nothing until the window is key; losing and
    /// regaining the window, or moving into one of its threads, keeps it open; another room, and the same room after
    /// no timeline was shown, are opened again.
    @Test func driverReportsEachRoomOpeningOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let sink = RecordingReceiptSink()
        let driver = ReceiptGateDriver(idle: SettableIdle(.seconds(1)), clock: clock, sink: sink)
        let scene = AttentionScene(now: clock.now())
        let other = try RoomId("!other:example.org")
        let sequence: [AttentionFacts] = [
            scene.facts(rows: [], window: .notAttended),
            scene.facts(rows: []),
            scene.facts(rows: [], window: .notAttended),
            scene.facts(rows: []),
            scene.facts(rows: [], thread: .thread(root: try EventId("$root"))),
            scene.facts(rows: [], room: other),
            scene.noTimeline(),
            scene.facts(rows: [], room: other),
        ]
        let run: @MainActor () async -> Void = { await driver.run() }
        let running = time.activity.root("test.receiptGate", operation: run)
        _ = await sink.waitFor(1)

        // Act
        for (index, facts) in sequence.enumerated() {
            driver.factsChanged(facts)
            _ = await sink.waitFor(index + 2)
        }
        let opened = sink.recorded.dropFirst().map { $0.openedRoom?.room.rawValue ?? "-" }
        running.cancel()
        await running.value

        // Assert
        #expect(opened == ["-", "!room:example.org", "-", "-", "-", "!other:example.org", "-", "!other:example.org"])
    }
}
