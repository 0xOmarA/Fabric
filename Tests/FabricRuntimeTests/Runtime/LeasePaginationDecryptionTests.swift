import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The lease's pagination controller (`AccountRuntime.paginationController`, which the app's `LeasePagination` and the
/// host's `paginate` line keep): an encrypted event a timeline pages into a gap is classified from the owner's sources,
/// as sync and the notification gap fill classify it (EI 1.20, 1.22). The app's controller once decrypted over detached
/// sources, so such an event was `unknown`, got no key request, and re-paging overwrote the reason sync had recorded.
@Suite(.scratchDirectory)
struct LeasePaginationDecryptionTests {
    /// Alice has been in a shared-history room since before Bob's message, this device received before it was sent,
    /// and no key backup exists, so a page that brings Bob's message whose session never arrived records
    /// `keyNotYetReceived` and asks Bob's devices for the key; detached sources answer `unknown` and ask for nothing.
    @Test func aPagedEventWithoutItsKeyIsRecordedNotYetReceivedAndItsKeyRequested() async throws {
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
        let room = try RoomId("!paged:fabric.test")
        let history = try PagedHistory(room: room, owner: account.userId)
        try await history.place(through: owner)
        let gap = try #require(try await history.gap(through: owner))
        let server = PagedHistoryServer(page: history.page)
        let controller = owner.paginationController(sender: server, time: unit.environment.time)

        // Act
        let result = await controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(50)))
        let reason = try await history.reason(through: owner)
        let ledger = try await KeyRequestLedger.reading(of: history.session, in: room, through: owner)
        let pages = server.pages
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(pages == 1)
        #expect(result.paged)
        #expect(reason == .askingOtherDevices(.keyNotYetReceived))
        #expect(ledger == KeyRequestLedgerReading(rows: 1, session: .openedAndNotSent))
    }
}

extension PaginationResult {
    /// Whether the demand fetched and placed pages.
    fileprivate var paged: Bool {
        if case .paged = self {
            return true
        }
        return false
    }
}
