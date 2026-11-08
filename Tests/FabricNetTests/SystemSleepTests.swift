import FabricAPI
import FabricCore
import FabricNet
import Testing

/// The coordinator's sleeps on the system clock (BB CR-W13-3): a cancelled sleep releases its timer at once, so the
/// deadline watch every exchange ends when it completes leaves nothing behind for the rest of its deadline (W13.1's
/// idle soak found about 2,000 such leftovers of `ContinuousClock.sleep`).
///
/// No test here waits for real time: every deadline is an hour away and every sleep ends by cancellation. A sleep on
/// the system clock is an external wait of its activity (backbone 3.7), armed in the same critical section that arms
/// its timer and ended in the one that cancels it, so each test reads its own activity's snapshot instead of the
/// process-wide timer count, which other suites running beside it move.
struct SystemSleepTests {
    /// Two hundred hour-long sleeps are armed; cancelling their tasks ends every sleep with `CancellationError` and
    /// leaves no sleep pending, long before any deadline.
    @Test func cancelledSleepsReleaseTheirTimersAtOnce() async throws {
        // Arrange
        let activity = Activity.tracked()
        let deadline = TimeSource.system.continuousNow.advanced(by: .seconds(3_600))
        let sleepers = (0..<200).map { _ in
            activity.root("test.sleeper") { () -> SleepEnding in
                do {
                    try await SystemSleep.sleep(until: deadline)
                    return .returned
                } catch {
                    return .cancelled
                }
            }
        }
        await activity.quiescent()
        let pendingBeforeCancel = activity.snapshot?.external.count

        // Act
        sleepers.forEach { $0.cancel() }
        var endings: [SleepEnding] = []
        for sleeper in sleepers {
            endings.append(await sleeper.value)
        }

        // Assert
        #expect(pendingBeforeCancel == 200)
        #expect(endings == Array(repeating: .cancelled, count: 200))
        #expect(activity.snapshot?.external == [])
        #expect(activity.snapshot?.live == 0)
    }

    /// A task cancelled before it sleeps ends the sleep at once without arming a timer.
    @Test func sleepOfACancelledTaskEndsWithoutATimer() async throws {
        // Arrange
        let gate = SleepGate()
        let sleeper = Task { () -> SleepEnding in
            await gate.wait()
            do {
                try await SystemSleep.sleep(until: TimeSource.system.continuousNow.advanced(by: .seconds(3_600)))
                return .returned
            } catch {
                return .cancelled
            }
        }
        sleeper.cancel()

        // Act
        await gate.open()
        let ending = await sleeper.value

        // Assert
        #expect(ending == .cancelled)
    }

    /// Capability through the production clocks: a coordinator on the system clocks, as every composition root builds
    /// it (with a tracked activity so the test can see its waits), watches an exchange's deadline with a system sleep
    /// while the exchange runs and holds none once it completed; its census counts that one armed timer
    /// (`timers.systemSleep`, CR-W13-70) and is back at its baseline afterwards.
    @Test func coordinatorOnTheSystemClockLeavesNoTimerAfterAnExchange() async throws {
        // Arrange
        let activity = Activity.tracked()
        let time = TimeSource(continuous: TimeSource.system.continuous, suspending: TimeSource.system.suspending, activity: activity)
        let census = ResourceCensus(activity: activity)
        let transport = ScriptedTransport()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: FixedAccounts(homeservers: [account: try HomeserverURL(validating: "https://matrix.fabric.test")]),
                credentials: ScriptedCredentials(), transport: transport, time: time, receipts: time, jitter: .none,
                backstops: .following(time), spill: .memoryOnly, census: census))
        let before = census.snapshot()
        let read = activity.root("test.read") {
            await outcome { () throws(NetworkFailure) in
                try await coordinator.read(
                    GetVersions(), scope: .account(account), options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: .random())))
            }
        }
        let exchange = await transport.next()
        await activity.quiescent()
        let pendingWhileRunning = activity.snapshot?.external.sorted()
        let timersWhileRunning = census.snapshot()[.live(CensusName("timers.systemSleep"))]

        // Act
        exchange.respond(status: 200, headers: ["Content-Type": "application/json"], body: #"{"versions":["v1.11"]}"#)
        let result = await read.value

        // Assert
        #expect(pendingWhileRunning == ["SystemSleep", "net.exchange"])
        #expect(result.failure == nil)
        #expect(activity.snapshot?.external == [])
        #expect(activity.snapshot?.live == 0)
        #expect(transport.requests.count == 1)
        #expect(timersWhileRunning == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }
}

/// How a sleeper's sleep ended.
private enum SleepEnding: Equatable {
    /// It reached its deadline.
    case returned
    /// It threw `CancellationError`.
    case cancelled
}

/// Holds a task until the test opens it.
private actor SleepGate {
    /// Whether it is open.
    private var isOpen = false
    /// The task waiting.
    private var waiter: CheckedContinuation<Void, Never>?

    /// Returns once the gate is open.
    func wait() async {
        guard !isOpen else {
            return
        }
        await withCheckedContinuation { waiter = $0 }
    }

    /// Opens the gate.
    func open() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }
}
