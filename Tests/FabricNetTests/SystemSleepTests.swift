import FabricAPI
import FabricCore
import FabricNet
import Testing

/// The coordinator's sleeps on the system clock (BB CR-W13-2): a cancelled sleep releases its timer at once, so the
/// deadline watch every exchange ends when it completes leaves nothing behind for the rest of its deadline (W13.1's
/// idle soak found about 2,000 such leftovers of `ContinuousClock.sleep`).
///
/// Only this suite sleeps on the system clock in its process, so the count of armed timers is the suite's own.
@Suite(.serialized)
struct SystemSleepTests {
    /// Two hundred hour-long sleeps are armed; cancelling their tasks ends every sleep with `CancellationError` and
    /// leaves no timer armed, long before any deadline.
    @Test(.timeLimit(.minutes(1))) func cancelledSleepsReleaseTheirTimersAtOnce() async throws {
        // Arrange
        let deadline = ContinuousClock.now.advanced(by: .seconds(3_600))
        let sleepers = (0..<200).map { _ in
            Task { () -> SleepEnding in
                do {
                    try await SystemSleep.sleep(until: deadline)
                    return .returned
                } catch {
                    return .cancelled
                }
            }
        }
        try await Self.waitUntilArmed(200)

        // Act
        sleepers.forEach { $0.cancel() }
        var endings: [SleepEnding] = []
        for sleeper in sleepers {
            endings.append(await sleeper.value)
        }

        // Assert
        #expect(endings == Array(repeating: .cancelled, count: 200))
        #expect(SystemSleep.armedTimers == 0)
    }

    /// A sleep of 50 ms returns once the system clock has passed its deadline, and its timer is released.
    @Test(.timeLimit(.minutes(1))) func sleepReturnsAtItsDeadline() async throws {
        // Arrange
        let start = ContinuousClock.now
        let deadline = start.advanced(by: .milliseconds(50))

        // Act
        try await SystemSleep.sleep(until: deadline)

        // Assert
        #expect(ContinuousClock.now >= deadline)
        #expect(SystemSleep.armedTimers == 0)
    }

    /// A task cancelled before it sleeps ends the sleep at once without arming a timer.
    @Test(.timeLimit(.minutes(1))) func sleepOfACancelledTaskEndsWithoutATimer() async throws {
        // Arrange
        let gate = SleepGate()
        let sleeper = Task { () -> SleepEnding in
            await gate.wait()
            do {
                try await SystemSleep.sleep(until: ContinuousClock.now.advanced(by: .seconds(3_600)))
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
        #expect(SystemSleep.armedTimers == 0)
    }

    /// Capability through the production clocks: a coordinator on `TimeSource.system`, as every composition root builds
    /// it, watches an exchange's deadline with an armed system timer while the exchange runs and holds none once it
    /// completed.
    @Test(.timeLimit(.minutes(1))) func coordinatorOnTheSystemClockLeavesNoTimerAfterAnExchange() async throws {
        // Arrange
        let transport = ScriptedTransport()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: FixedAccounts(homeservers: [account: try HomeserverURL(validating: "https://matrix.fabric.test")]),
                credentials: ScriptedCredentials(), transport: transport, time: .system, spill: .memoryOnly))
        let read = Task {
            try await coordinator.read(
                GetVersions(), scope: .account(account), options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: .random())))
        }
        let exchange = await transport.next()
        try await Self.waitUntilArmed(1)

        // Act
        exchange.respond(status: 200, headers: ["Content-Type": "application/json"], body: #"{"versions":["v1.11"]}"#)
        _ = try await read.value
        try await Self.waitUntilArmed(0)

        // Assert
        #expect(SystemSleep.armedTimers == 0)
        #expect(transport.requests.count == 1)
    }

    /// Yields until exactly `count` timers are armed; fails after a bounded number of turns.
    private static func waitUntilArmed(_ count: Int) async throws {
        for _ in 0..<100_000 where SystemSleep.armedTimers != count {
            await Task.yield()
        }
        try #require(SystemSleep.armedTimers == count)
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
