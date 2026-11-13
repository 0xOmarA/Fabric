import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The lease's loader of events by ID (`AccountRuntime.eventLoader`, which the app's `LeaseEventLoading` keeps): a
/// reply target or thread root it fetches is stored unplaced and, when encrypted, classified from the owner's sources
/// as sync and pagination classify it (DC 8.8, EI 1.20, 1.22), and the lease keeps one loader for every view.
@Suite(.scratchDirectory)
struct LeaseEventLoaderTests {
    /// Bob's encrypted message is the target of a reply this store never received: the lease's loader fetches it once,
    /// stores it unplaced, records `keyNotYetReceived` and asks Bob's devices for the key; the lease hands every caller
    /// that one loader, and a second load answers from the store without a request.
    @Test func theLeasesLoaderStoresAFetchedEncryptedTargetUnplacedAndAsksForItsKey() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        try await unit.installCrossSignedOwnDevice(of: account.userId, account: account.key)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let room = try RoomId("!fetched:fabric.test")
        let history = try PagedHistory(room: room, owner: account.userId)
        try await history.place(through: owner)
        let server = PagedHistoryServer(page: history.page)
        let clocks = unit.environment.time
        let loader = try #require(owner.leaseScoped(EventLoader.self) { owner.eventLoader(sender: server, time: clocks) }.current)

        // Act
        let kept = owner.leaseScoped(EventLoader.self) { owner.eventLoader(sender: server, time: clocks) }.current
        let load = await loader.load(history.paged, in: room, trace: .random())
        let again = await loader.load(history.paged, in: room, trace: .random())
        let reason = try await history.reason(through: owner)
        let ledger = try await KeyRequestLedger.reading(of: history.session, in: room, through: owner)
        let fetches = server.fetches
        await runtime.quit(.terminating)
        await running.value

        // Assert
        guard case .stored(let stored) = load else {
            Issue.record("not stored: \(load)")
            return
        }
        #expect(stored.placement == .unplaced)
        #expect(again == load)
        #expect(kept === loader)
        #expect(fetches == 1)
        #expect(reason == .askingOtherDevices(.keyNotYetReceived))
        #expect(ledger == KeyRequestLedgerReading(rows: 1, session: .openedAndNotSent))
    }
}

extension LeaseScoped {
    /// The lease's value while it runs.
    fileprivate var current: Value? {
        if case .current(let value) = self { value } else { nil }
    }
}
