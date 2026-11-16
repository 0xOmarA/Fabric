import FabricTestHarness
import Testing

/// Self-tests of `Timeline` (docs/TESTING.md 2 "Processes"; ES 1.13.8) over scripted hosts and listeners, so every
/// interleaving the real processes can show (an answer on its way to a host, a request on its way to its listener, a
/// listener that moved between two reads, signals between the hosts of a root) is played exactly. Nothing runs and no
/// time passes.
@Suite struct TimelineTests {
    /// An answer the listener has finished writing still counts at its host until the host consumed it: the host's
    /// first settle reports the exchange, the listener none, so the timeline settles the host again and returns only
    /// once the host reports it consumed.
    @Test func settleWaitsUntilTheHostConsumedTheAnswerItsListenerFinished() async throws {
        // Arrange
        let log = TimelineCallLog()
        let host = ScriptedHost("alice", log: log, exchanges: [1, 0])
        let listener = ScriptedListener("alice-listener", log: log, parked: [ScriptedCounts(open: 0, received: 3)])
        let timeline = Timeline()
        _ = await timeline.join(host, through: listener)

        // Act
        try await timeline.settle()

        // Assert
        #expect(host.settles == 2)
        #expect(await timeline.statistics.transits == 1)
    }

    /// A request the host sent counts at the host before its listener received it: the listener first reports nothing
    /// open, then the request parked, and the timeline returns only after the listener holds it.
    @Test func settleWaitsUntilTheListenerHoldsTheRequestTheHostSent() async throws {
        // Arrange
        let log = TimelineCallLog()
        let host = ScriptedHost("alice", log: log, exchanges: [1])
        let listener = ScriptedListener(
            "alice-listener", log: log, parked: [ScriptedCounts(open: 0, received: 4), ScriptedCounts(open: 1, received: 5)],
            current: [ScriptedCounts(open: 1, received: 5)])
        let timeline = Timeline()
        _ = await timeline.join(host, through: listener)

        // Act
        try await timeline.settle()

        // Assert
        #expect(listener.parkedCalls == 2)
        #expect(await timeline.statistics.rounds == 2)
    }

    /// A request that arrived and finished between the listener's two reads of a round leaves its open count as it was
    /// but moves its received count: the round does not count as settled, and the next one does.
    @Test func settleRepeatsWhenTheListenerReceivedARequestDuringTheRound() async throws {
        // Arrange
        let log = TimelineCallLog()
        let host = ScriptedHost("alice", log: log, exchanges: [1])
        let listener = ScriptedListener(
            "alice-listener", log: log, parked: [ScriptedCounts(open: 1, received: 5), ScriptedCounts(open: 1, received: 6)],
            current: [ScriptedCounts(open: 1, received: 6)])
        let timeline = Timeline()
        _ = await timeline.join(host, through: listener)

        // Act
        try await timeline.settle()

        // Assert
        #expect(host.settles == 2)
        #expect(await timeline.statistics.transits == 1)
    }

    /// A long poll the host cancelled while its listener held it parked (a yield does) is no longer on the host's wire,
    /// and the listener reports it open, parked and abandoned until its own timer ends it: the requests a client still
    /// has open are what the host's exchanges match, so the first round settles.
    @Test func settleLeavesOutAParkedRequestItsClientAbandoned() async throws {
        // Arrange
        let log = TimelineCallLog()
        let host = ScriptedHost("agent", log: log, exchanges: [0])
        let listener = ScriptedListener("agent-listener", log: log, parked: [ScriptedCounts(open: 1, abandoned: 1, received: 7)])
        let timeline = Timeline()
        _ = await timeline.join(host, through: listener)

        // Act
        try await timeline.settle()

        // Assert
        #expect(await timeline.statistics.rounds == 1)
        #expect(await timeline.statistics.transits == 0)
    }

    /// A settle first notes a write at every running host's listener, before it reads any of them, so each long poll a
    /// listener holds parked asks tuwunel again for what the test wrote straight at it; a stopped host's listener is
    /// not read and not noted.
    @Test func settleNotesAWriteAtEveryRunningHostsListenerBeforeItReadsAny() async throws {
        // Arrange
        let log = TimelineCallLog()
        let timeline = Timeline()
        _ = await timeline.join(ScriptedHost("alice", log: log), through: ScriptedListener("alice-listener", log: log))
        _ = await timeline.join(ScriptedHost("bob", log: log), through: ScriptedListener("bob-listener", log: log))
        let carol = await timeline.join(ScriptedHost("carol", log: log), through: ScriptedListener("carol-listener", log: log))
        try await timeline.stopped(carol)

        // Act
        try await timeline.settle()

        // Assert
        #expect(Array(log.calls.prefix(3)) == ["alice-listener.note", "bob-listener.note", "alice-listener.parked"])
        #expect(log.calls.filter { $0.hasSuffix(".note") } == ["alice-listener.note", "bob-listener.note"])
    }

    /// An advance notes a write once, at its start: the settles around its steps do not, since the test does nothing
    /// while an advance runs.
    @Test func advanceNotesAWriteOnlyBeforeItsFirstStep() async throws {
        // Arrange
        let log = TimelineCallLog()
        let timeline = Timeline()
        _ = await timeline.join(
            ScriptedHost("alice", log: log, deadlines: [.seconds(10), .seconds(20)]),
            through: ScriptedListener("alice-listener", log: log, deadlines: [.seconds(10), .seconds(20)]))

        // Act
        try await timeline.advance(by: .seconds(30))

        // Assert
        #expect(log.calls.first == "alice-listener.note")
        #expect(log.calls.filter { $0.hasSuffix(".note") }.count == 1)
        #expect(await timeline.statistics.steps == 3)
        #expect(await timeline.statistics.notedWrites == 1)
    }

    /// A signal a host posted reaches every other host of its root once, and no host of another root nor the poster;
    /// the hosts are settled again after the delivery.
    @Test func settleRelaysAPostedSignalToTheOtherHostsOfItsRootOnly() async throws {
        // Arrange
        let log = TimelineCallLog()
        let signal = RelayedSignal(code: "yieldRequested", account: "a1")
        let app = ScriptedHost("app", scope: "mac-1", log: log, posted: [signal])
        let agent = ScriptedHost("agent", scope: "mac-1", log: log)
        let other = ScriptedHost("other", scope: "mac-2", log: log)
        let timeline = Timeline()
        for host in [app, agent, other] {
            _ = await timeline.join(host, through: ScriptedListener("\(host.name)-listener", log: log))
        }

        // Act
        try await timeline.settle()
        try await timeline.settle()

        // Assert
        #expect(agent.delivered == [signal])
        #expect(app.delivered == [])
        #expect(other.delivered == [])
        #expect(agent.settles == 3)
    }

    /// A stopped host is not settled, and a signal posted to it waits: once it is resumed, the next settle delivers it.
    @Test func stoppedHostGetsTheSignalsPostedMeanwhileOnceResumed() async throws {
        // Arrange
        let log = TimelineCallLog()
        let signal = RelayedSignal(code: "yieldRequested", account: "a1")
        let agent = ScriptedHost("agent", log: log)
        let app = ScriptedHost("app", log: log, posted: [signal])
        let timeline = Timeline()
        let stopped = await timeline.join(agent, through: ScriptedListener("agent-listener", log: log))
        _ = await timeline.join(app, through: ScriptedListener("app-listener", log: log))
        try await timeline.stopped(stopped)

        // Act
        try await timeline.settle()
        let whileStopped = agent.delivered
        let settlesWhileStopped = agent.settles
        try await timeline.resumed(stopped)
        try await timeline.settle()

        // Assert
        #expect(whileStopped == [])
        #expect(settlesWhileStopped == 0)
        #expect(agent.delivered == [signal])
    }

    /// A host whose process ended is neither settled nor waited for at its listener, and a signal posted to it is
    /// dropped.
    @Test func endedHostIsLeftOutOfSettling() async throws {
        // Arrange
        let log = TimelineCallLog()
        let killed = ScriptedHost("killed", log: log, exchanges: [1])
        let app = ScriptedHost("app", log: log, posted: [RelayedSignal(code: "storeCommitted", account: "a1")])
        let timeline = Timeline()
        _ = await timeline.join(killed, through: ScriptedListener("killed-listener", log: log))
        _ = await timeline.join(app, through: ScriptedListener("app-listener", log: log))
        killed.end()

        // Act
        try await timeline.settle()

        // Assert
        #expect(log.calls(startingWith: "killed") == [])
        #expect(app.settles == 1)
    }

    /// An advance steps to each earliest deadline among the hosts and the listeners in turn: the hosts move to just
    /// before the step's instant, then the listeners to it, then the hosts the last millisecond, settling around each.
    /// Two hosts share the first deadline, so neither advances alone.
    @Test func advanceStepsToEachEarliestDeadlineListenersBeforeHosts() async throws {
        // Arrange
        let log = TimelineCallLog()
        let alice = ScriptedHost("alice", log: log, deadlines: [.seconds(10)])
        let bob = ScriptedHost("bob", log: log, deadlines: [.seconds(10)])
        let timeline = Timeline()
        _ = await timeline.join(alice, through: ScriptedListener("alice-listener", log: log, deadlines: [.seconds(30)]))
        _ = await timeline.join(bob, through: ScriptedListener("bob-listener", log: log))

        // Act
        try await timeline.advance(by: .seconds(40))

        // Assert
        #expect(
            log.calls.filter { $0.hasPrefix("alice") && $0.contains(".advance(") } == [
                "alice.advance(9999)", "alice-listener.advance(10000)", "alice.advance(1)",
                "alice.advance(19999)", "alice-listener.advance(20000)", "alice.advance(1)",
                "alice.advance(9999)", "alice-listener.advance(10000)", "alice.advance(1)",
            ])
        #expect(await timeline.now == .seconds(40))
    }

    /// A host whose deadlines all come before anything else is due advances alone through them in one line, with its
    /// listener frozen meanwhile, and the listener then moves by as much.
    @Test func loneHostAdvancesThroughItsOwnDeadlinesInOneLine() async throws {
        // Arrange
        let log = TimelineCallLog()
        let polls = (1...9).map { Duration.seconds($0) }
        let host = ScriptedHost("app", log: log, deadlines: polls)
        let timeline = Timeline()
        _ = await timeline.join(host, through: ScriptedListener("app-listener", log: log, deadlines: [.seconds(30)]))

        // Act
        try await timeline.advance(by: .seconds(10))

        // Assert
        #expect(
            log.calls.filter { $0.contains(".advance(") || $0.contains(".alone(") || $0.hasSuffix("freeze") || $0.hasSuffix("thaw") } == [
                "app-listener.freeze", "app.alone(10000)", "app-listener.advance(10000)", "app-listener.thaw",
            ])
        #expect(await timeline.statistics.steps == 1)
    }

    /// A lone host's advance stops after the wake that started an exchange; every other clock moves to that instant
    /// before its frozen listener lets the request go on, and the advance goes on from there.
    @Test func loneHostThatStartsAnExchangeStopsTheOthersAtItsInstant() async throws {
        // Arrange
        let log = TimelineCallLog()
        let app = ScriptedHost("app", log: log, deadlines: [.seconds(1), .seconds(2), .seconds(3)], outside: [.seconds(2)])
        let agent = ScriptedHost("agent", log: log)
        let timeline = Timeline()
        _ = await timeline.join(app, through: ScriptedListener("app-listener", log: log))
        _ = await timeline.join(agent, through: ScriptedListener("agent-listener", log: log))

        // Act
        try await timeline.advance(by: .seconds(5))

        // Assert
        #expect(
            log.calls.filter { $0.contains(".advance(") || $0.contains(".alone(") || $0.hasSuffix("freeze") || $0.hasSuffix("thaw") } == [
                "app-listener.freeze", "app.alone(5000)", "agent.advance(2000)", "app-listener.advance(2000)", "agent-listener.advance(2000)",
                "app-listener.thaw",
                "app-listener.freeze", "app.alone(3000)", "agent.advance(3000)", "app-listener.advance(3000)", "agent-listener.advance(3000)",
                "app-listener.thaw",
            ])
        #expect(await timeline.now == .seconds(5))
    }

    /// A host deadline and a listener deadline at the same instant: the listener reaches the instant first, so a long
    /// poll the server ends there is answered before any timer of the host due then runs.
    @Test func sharedDeadlineRunsTheListenerBeforeTheHost() async throws {
        // Arrange
        let log = TimelineCallLog()
        let host = ScriptedHost("alice", log: log, deadlines: [.seconds(30)])
        let listener = ScriptedListener("alice-listener", log: log, deadlines: [.seconds(30)])
        let timeline = Timeline()
        _ = await timeline.join(host, through: listener)

        // Act
        try await timeline.advance(by: .seconds(30))

        // Assert
        #expect(log.calls.filter { $0.contains(".advance(") } == ["alice.advance(29999)", "alice-listener.advance(30000)", "alice.advance(1)"])
    }

    /// While the machine sleeps only continuous sleepers wake, so a host's suspending deadline bounds no step: one sleep
    /// moves the hosts' continuous clocks and the listener in a single step.
    @Test func sleepIsNotSteppedBySuspendingDeadlines() async throws {
        // Arrange
        let log = TimelineCallLog()
        let host = ScriptedHost("alice", log: log, deadlines: [.seconds(5)], sleepsOn: .suspending)
        let listener = ScriptedListener("alice-listener", log: log)
        let timeline = Timeline()
        _ = await timeline.join(host, through: listener)

        // Act
        try await timeline.sleepMachine(for: .seconds(60))

        // Assert
        #expect(
            log.calls.filter { $0.contains(".advance(") } == [
                "alice.advance(59999, asleep)", "alice-listener.advance(60000)", "alice.advance(1, asleep)",
            ])
    }

    /// A stopped host's clocks stand still through an advance while its listener moves with the others.
    @Test func stoppedHostIsNotAdvancedButItsListenerIs() async throws {
        // Arrange
        let log = TimelineCallLog()
        let agent = ScriptedHost("agent", log: log)
        let timeline = Timeline()
        let member = await timeline.join(agent, through: ScriptedListener("agent-listener", log: log))
        try await timeline.stopped(member)

        // Act
        try await timeline.advance(by: .seconds(120))

        // Assert
        #expect(log.calls.filter { $0.contains(".advance(") } == ["agent-listener.advance(120000)"])
    }

    /// An advance by part of a millisecond is refused before anything moves: the clocks' lines carry whole milliseconds.
    @Test func advanceByPartOfAMillisecondIsRefused() async throws {
        // Arrange
        let log = TimelineCallLog()
        let timeline = Timeline()
        _ = await timeline.join(ScriptedHost("alice", log: log), through: ScriptedListener("alice-listener", log: log))

        // Act
        let failure = await #expect(throws: TimelineFailure.self) {
            try await timeline.advance(by: .microseconds(1_500))
        }

        // Assert
        #expect(failure == .subMillisecond(.microseconds(1_500)))
        #expect(log.calls == [])
    }

    /// The agent alone after the app quit joins through the app's listener (`join(_:sharingListenerOf:)`): an advance of
    /// 20 s moves that listener 20 s, as it moves the agent's clock, not once for each member that ever used it.
    @Test func aListenerSharedWithAnEndedHostMovesOncePerStep() async throws {
        // Arrange
        let log = TimelineCallLog()
        let app = ScriptedHost("app", log: log)
        let agent = ScriptedHost("agent", log: log, deadlines: [.seconds(5), .seconds(12)])
        let timeline = Timeline()
        let first = await timeline.join(app, through: ScriptedListener("app-listener", log: log, deadlines: [.seconds(8)]))
        app.end()
        _ = try await timeline.join(agent, sharingListenerOf: first)

        // Act
        try await timeline.advance(by: .seconds(20))
        let listenerMoved = Self.moved(log.calls(startingWith: "app-listener.advance("))
        let agentMoved = Self.moved(log.calls(startingWith: "agent.advance") + log.calls(startingWith: "agent.alone"))

        // Assert
        #expect(listenerMoved == 20_000, "\(log.calls)")
        #expect(agentMoved == 20_000, "\(log.calls)")
    }

    /// The milliseconds the logged `advance(...)` lines moved in all.
    static func moved(_ lines: [String]) -> Int {
        lines.compactMap { line in
            line.split(separator: "(").last.flatMap { Int($0.prefix { $0.isNumber }) }
        }.reduce(0, +)
    }
}
