import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The activity log's agent-side producers outside a call (agent access 11): the approval events the agent observes
/// between two verified readings of the grants, and the `agentStatusChanged` signal the app's pane refreshes on, posted
/// at most once a second on the injected clock.
@Suite(.scratchDirectory)
struct ActivityEventsTests {
    /// A homeserver instant.
    private static let noon = ServerInstant(milliseconds: 20_000 * 86_400_000 + 43_200_000)

    /// The first change posts at once; changes within the next second fold into one trailing post when the second
    /// ends; a change after a quiet second posts at once again.
    @Test func activityChangesAreSignalledAtMostOncePerSecond() async {
        // Arrange
        let time = ManualTimeSource()
        let signals = RecordedSignals()
        let signal = ActivitySignal(signals: signals, time: time.timeSource)

        // Act
        await signal.changed()
        let first = signals.posted.count
        for _ in 0..<3 {
            await signal.changed()
        }
        await time.advance(by: .milliseconds(999))
        let withinTheSecond = signals.posted.count
        await time.advance(by: .milliseconds(1))
        let trailing = signals.posted.count
        await time.advance(by: .seconds(5))
        await signal.changed()
        let afterQuiet = signals.posted.count

        // Assert
        #expect(first == 1)
        #expect(withinTheSecond == 1)
        #expect(trailing == 2)
        #expect(afterQuiet == 3)
        #expect(signals.posted.allSatisfy { $0 == .agentStatusChanged })
    }

    /// Between verified readings the agent records what the user decided: an approval, a widening, an added account,
    /// a denial and a revocation, each one row naming the access the client holds after it; an event of one account
    /// carries it, one of several accounts or a denial is account-less, and every row is dated on a homeserver clock
    /// (an account-less one on any registered account's). The first reading is the baseline and records nothing.
    @Test func approvalEventsAreRecordedBetweenVerifiedReadings() async throws {
        // Arrange
        let world = try await GrantWorld.make("approvals")
        let store = try await AgentStatusStore.open(world.paths, profile: .host)
        let signals = RecordedSignals()
        let signal = ActivitySignal(signals: signals, time: ManualTimeSource().timeSource)
        let recorder = ApprovalEventRecorder(store: store, serverTime: { _ in Self.noon }, anyTime: { Self.noon }, signal: signal)
        let observe = { () async -> [ApprovalEvent] in
            await world.grants.noteChanged()
            return await recorder.observe(await world.grants.current()).map(\.event)
        }
        let baseline = await observe()

        // Act
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body(.read, classes: [.read]))
        let approved = await observe()
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body())
        let widened = await observe()
        try await world.approve(on: [GrantWorld.alice, GrantWorld.bob], body: GrantWorld.body())
        let added = await observe()
        try await world.writer.deny(try world.request(for: GrantWorld.script, verifiedFor: [GrantWorld.alice]))
        try await world.writer.remove(GrantWorld.claude.key)
        let deniedAndRevoked = await observe()
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(baseline.isEmpty)
        #expect(approved == [.approved])
        #expect(widened == [.widened])
        #expect(added == [.accountsChanged])
        #expect(Set(deniedAndRevoked) == [.denied, .revoked])
        #expect(
            rows.map(\.outcome).prefix(3) == [
                .approval(event: "approved", scope: .read), .approval(event: "widened", scope: .readAndSend),
                .approval(event: "accounts_changed", scope: .readAndSend),
            ])
        #expect(Set(rows.dropFirst(3).compactMap(\.outcome)) == [.approval(event: "denied", scope: nil), .approval(event: "revoked", scope: nil)])
        #expect(rows.prefix(3).map(\.account) == [GrantWorld.alice, GrantWorld.alice, GrantWorld.bob])
        #expect(rows.map(\.at) == Array(repeating: Self.noon, count: 5))
        #expect(rows.dropFirst(3).map(\.account) == [nil, nil])
        #expect(rows.allSatisfy { $0.tool == nil })
        #expect(signals.posted == [.agentStatusChanged])
        await signal.stop()
    }

    /// An approval of several accounts is dated on a clock the process already knows and never asks any of its
    /// accounts' servers: a request to one whose clock is unknown would be the one in flight when that account's own
    /// call needs its clock (the host test `dailyQuotaIsChargedOnTheAccountsHomeserverDay` hung on it). An approval
    /// of one account still reads that account's clock.
    @Test func approvalOfSeveralAccountsIsDatedWithoutAskingTheirServers() async throws {
        // Arrange
        let world = try await GrantWorld.make("approvals-several")
        let store = try await AgentStatusStore.open(world.paths, profile: .host)
        let asked = Mutex<[AccountKey]>([])
        let later = ServerInstant(milliseconds: Self.noon.milliseconds + 60_000)
        let recorder = ApprovalEventRecorder(
            store: store,
            serverTime: { account in
                asked.withLock { $0.append(account) }
                return Self.noon
            }, anyTime: { later }, signal: ActivitySignal(signals: RecordedSignals(), time: ManualTimeSource().timeSource))
        await world.grants.noteChanged()
        await recorder.observe(await world.grants.current())

        // Act
        try await world.approve(on: [GrantWorld.alice, GrantWorld.bob])
        await world.grants.noteChanged()
        await recorder.observe(await world.grants.current())
        let askedForBoth = asked.withLock { $0 }
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body(.read, classes: [.read]))
        await world.grants.noteChanged()
        await recorder.observe(await world.grants.current())
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(askedForBoth.isEmpty)
        #expect(rows.first?.account == nil)
        #expect(rows.first?.at == later)
        #expect(asked.withLock { $0 }.isEmpty == false)
        #expect(rows.dropFirst().allSatisfy { $0.account != nil ? $0.at == Self.noon : $0.at == later })
    }

    /// A reading that is not verified says nothing about what the user decided: it records nothing and keeps the
    /// baseline, so the next verified reading reports only what changed since the last verified one.
    @Test func unverifiedReadingKeepsTheBaseline() async throws {
        // Arrange
        let world = try await GrantWorld.make("unverified")
        let store = try await AgentStatusStore.open(world.paths, profile: .host)
        let recorder = ApprovalEventRecorder(
            store: store, serverTime: { _ in Self.noon }, signal: ActivitySignal(signals: RecordedSignals(), time: ManualTimeSource().timeSource))
        try await world.approve(on: [GrantWorld.alice])
        await world.grants.noteChanged()
        await recorder.observe(await world.grants.current())

        // Act
        let duringOutage = await recorder.observe(.anchorUnverified(.missing))
        await world.grants.noteChanged()
        let afterOutage = await recorder.observe(await world.grants.current())
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(duringOutage.isEmpty)
        #expect(afterOutage.isEmpty)
        #expect(rows.isEmpty)
    }
}
