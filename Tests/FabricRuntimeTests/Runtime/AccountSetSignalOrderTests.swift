import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The process runtime subscribes its signals before it reads the registry (BB 2.5, PN 1.3.2): an account signed in
/// while the runtime starts, committed after its first read of the account set began and announced with
/// `accountsChanged` before the helpers that follow the signals ran, is read again and owned with no clock moved.
///
/// Each case holds back every subscription made after the runtime's creation recovery (`HoldingSubscriptionsAtRecovery`),
/// which is the step before the helpers are added, and signs the account in inside the first read
/// (`AccountSetFirstRead`), admitting the held subscriptions once the sign-in posted. A subscription made inside a
/// helper's own task, which is where the runtime made them before CR-W13-146, then misses every post of the sign-in,
/// and the account gets no ownership loop until a safety pass five minutes later: on the manual clocks of a `HostRig`
/// the agent never owned an account signed in through it at launch (S-HANDOVER's admission hang, wait 7687).
@Suite(.scratchDirectory)
struct AccountSetSignalOrderTests {
    /// The sign-in goes through this process's own registry, whose `accountsChanged` the loopback delivers locally
    /// (the `signals` helper's subscription): the runtime reads the account set again and owns the account.
    @Test
    func anAccountThisProcessSignsInDuringTheFirstAccountSetReadIsOwnedWithNoClockMoved() async throws {
        // Arrange
        let time = ManualTimeSource()
        let signals = HeldSubscriptionSignals(ownPosts: .delivered)
        let firstRead = AccountSetFirstRead()
        let unit = try await RuntimeUnit.make(
            time: time.timeSource, accountSet: .firstRead(firstRead), creationRecoveries: HoldingSubscriptionsAtRecovery(signals: signals),
            signals: .given(signals))
        let key = try RuntimeUnit.newAccountKey()
        firstRead.during {
            _ = try await unit.signIn(key: key)
            signals.admitHeldSubscriptions()
        }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: key)
        let startedAt = time.continuous.now

        // Act
        let running = time.activity.root("test.runtime") { await runtime.run() }
        let outcome = await Self.start(firstRead: firstRead, recorder: recorder, time: time)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(firstRead.failure == nil)
        #expect(outcome.readAgain)
        #expect(outcome.owned)
        #expect(time.continuous.now == startedAt)
    }

    /// The sign-in goes through another process's registry, whose `accountsChanged` reaches this process only through
    /// its platform (the `platformSignals` helper's subscription, forwarded to the loopback): the runtime reads the
    /// account set again and owns the account.
    @Test
    func anAccountAnotherProcessSignsInDuringTheFirstAccountSetReadIsOwnedWithNoClockMoved() async throws {
        // Arrange
        let time = ManualTimeSource()
        let platform = HeldSubscriptionSignals(ownPosts: .dropped)
        let firstRead = AccountSetFirstRead()
        let unit = try await RuntimeUnit.make(
            time: time.timeSource, accountSet: .firstRead(firstRead), creationRecoveries: HoldingSubscriptionsAtRecovery(signals: platform),
            signals: .loopbackOver(platform))
        let other = try await AccountRegistry.open(unit.paths, writer: .app, profile: .host, signals: AnotherProcessSignals(platform: platform))
        let key = try RuntimeUnit.newAccountKey()
        firstRead.during {
            _ = try await unit.signIn(key: key, through: other)
            platform.admitHeldSubscriptions()
        }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: key)
        let startedAt = time.continuous.now

        // Act
        let running = time.activity.root("test.runtime") { await runtime.run() }
        let outcome = await Self.start(firstRead: firstRead, recorder: recorder, time: time)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(firstRead.failure == nil)
        #expect(outcome.readAgain)
        #expect(outcome.owned)
        #expect(time.continuous.now == startedAt)
    }

    /// The runtime's start up to its first settle after the sign-in in its first read: whether it read the account set
    /// again, and the account's ownership states once it is owned. A runtime that did not read again has nothing more
    /// to do without a clock moving, so its history is the one it has, without waiting.
    private static func start(firstRead: AccountSetFirstRead, recorder: OwnershipRecorder, time: ManualTimeSource) async -> StartOutcome {
        await firstRead.waitForAction()
        await time.settle()
        guard firstRead.reads > 1 else {
            return StartOutcome(readAgain: false, history: recorder.history)
        }
        return StartOutcome(readAgain: true, history: await recorder.waitForOwning())
    }
}

/// What a runtime's start did with an account signed in during its first read.
private struct StartOutcome {
    /// Whether it read the account set again before it settled.
    let readAgain: Bool
    /// The account's ownership states.
    let history: [OwnershipState]

    /// Whether the account was owned.
    var owned: Bool {
        history.contains(where: \.isOwning)
    }
}
