import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The bound on asking for the keys of history fetched for search (`HistoryKeyRequests`, the lead's decision of
/// 2026-11-17): a history page's undecryptable messages are asked for at most ten sessions a minute, newest first, and
/// read as waiting while their turn comes; a page the person scrolls to still asks at once.
@Suite(.scratchDirectory)
struct HistoryKeyRequestTests {
    /// A history page of fifteen messages, each of its own session: within the first minute the ten newest sessions are
    /// asked for and every one of the fifteen messages reads "Waiting for this message…" (asked for, or queued); after
    /// the minute the other five are asked for too. Fails if the page asked for all fifteen at once, asked the oldest
    /// first, or let a queued message read as "Unable to decrypt".
    @Test func aHistoryPageAsksTenSessionsAMinuteNewestFirstAndQueuedMessagesWait() async throws {
        // Arrange
        let scenario = try await Scenario.start(messages: 15)

        // Act
        let result = await scenario.controller.paginate(.searchBackfill(scenario.history.room))
        await scenario.time.settle()
        let reasonsInTheFirstMinute = try await scenario.history.reasons(through: scenario.owner)
        let openedInTheFirstMinute = try await scenario.opened()
        await scenario.time.advance(by: .seconds(61))
        try await scenario.commit()
        await scenario.time.settle()
        let openedAfterTheMinute = try await scenario.opened()
        await scenario.stop()

        // Assert
        guard case .paged = result else {
            Issue.record("the history page was not placed: \(result)")
            return
        }
        #expect(openedInTheFirstMinute == Array(repeating: false, count: 5) + Array(repeating: true, count: 10))
        #expect(reasonsInTheFirstMinute.allSatisfy { $0 == .askingOtherDevices(.keyNotYetReceived) })
        #expect(openedAfterTheMinute == Array(repeating: true, count: 15))
    }

    /// A page the person scrolls to is not bounded: all fifteen sessions are asked for at once. Fails if the bound
    /// reached a page that is not fetched history.
    @Test func aPageThePersonScrollsToAsksAtOnce() async throws {
        // Arrange
        let scenario = try await Scenario.start(messages: 15)
        let gap = try #require(try await scenario.history.gap(through: scenario.owner))

        // Act
        _ = await scenario.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(50)))
        let opened = try await scenario.opened()
        await scenario.stop()

        // Assert
        #expect(opened == Array(repeating: true, count: 15))
    }
}

/// An owning app runtime with a cross-signed own device to ask, a room whose gap a scripted page of `messages`
/// undecryptable messages fills, and the lease's pagination controller over that page.
private struct Scenario {
    /// The clock the history request job runs on.
    let time: ManualTimeSource
    /// The account's runtime fixture.
    let unit: RuntimeUnit
    /// The signed-in account.
    let account: RegisteredAccount
    /// The process that takes ownership of the account.
    let runtime: ProcessRuntime
    /// The task driving the process until it quits.
    let running: Task<Void, Never>
    /// The account runtime that stores and decrypts history.
    let owner: AccountRuntime
    /// The encrypted history page served to the account.
    let history: PagedHistory
    /// The owning account's pagination controller.
    let controller: PaginationController

    /// Starts the owning runtime and serves a history page with one session per message.
    static func start(messages: Int) async throws -> Scenario {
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
        let history = try PagedHistory(room: try RoomId("!history:example.org"), owner: account.userId, messages: messages)
        try await history.place(through: owner)
        let controller = owner.paginationController(sender: PagedHistoryServer(page: history.page), time: unit.environment.time)
        return Scenario(
            time: time, unit: unit, account: account, runtime: runtime, running: running, owner: owner, history: history, controller: controller)
    }

    /// Whether a key request was opened for each message's session, oldest first.
    func opened() async throws -> [Bool] {
        var opened: [Bool] = []
        for session in history.pagedSessions {
            let reading = try await KeyRequestLedger.reading(of: session, in: history.room, through: owner)
            opened.append(reading.session != .notOpened)
        }
        return opened
    }

    /// One commit of the owner, which wakes its job drain.
    func commit() async throws {
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
    }

    /// Quits the runtime.
    func stop() async {
        await runtime.quit(.terminating)
        await running.value
    }
}
