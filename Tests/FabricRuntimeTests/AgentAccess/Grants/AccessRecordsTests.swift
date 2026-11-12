import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `agent.sqlite`'s quota, activity and applied-control rows (agent access 11, 12.1): daily quotas survive a reopen and
/// reset on the homeserver's next day; reads are counted in one row per hour; the activity bounds hold at their
/// edges; a control request is applied once; a recreated file starts with the `history_reset` row.
@Suite(.scratchDirectory)
struct AccessRecordsTests {
    /// The client.
    private static let client = GrantWorld.claude.key
    /// Noon of day 20,000 on the homeserver's clock.
    private static let noon = ServerInstant(milliseconds: 20_000 * 86_400_000 + 43_200_000)

    /// The store under a fresh scratch folder.
    private static func store(_ name: String) async throws -> OpenedAgentStore {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: name))
        return OpenedAgentStore(paths: paths, store: try await AgentStatusStore.open(paths, profile: .host))
    }

    /// A send charge of `amount` at `at`.
    private static func send(_ amount: Int64, at: ServerInstant = noon) -> QuotaCharge {
        QuotaCharge(client: client, account: GrantWorld.alice, quota: .sends, amount: amount, limit: 1_000, at: at)
    }

    /// AA-T11's quota leg: a day's use is read back after reopening `agent.sqlite`, the charge that would pass the limit
    /// is refused with the next day as its reset, and the next day starts from zero.
    @Test func dailyQuotasReadBackAfterReopening() async throws {
        // Arrange
        let opened = try await Self.store("quota")
        _ = try await opened.store.chargeAccessQuota(Self.send(999))

        // Act
        let reopened = try await AgentStatusStore.open(opened.paths, profile: .host)
        let used = try await reopened.accessQuotaUse(client: Self.client, account: GrantWorld.alice, quota: .sends, at: Self.noon)
        let last = try await reopened.chargeAccessQuota(Self.send(1))
        let over = try await reopened.chargeAccessQuota(Self.send(1))
        let nextDay = try await reopened.chargeAccessQuota(Self.send(1, at: ServerInstant(milliseconds: 20_001 * 86_400_000)))

        // Assert
        #expect(used == 999)
        #expect(last == .charged(remaining: 0))
        #expect(over == .exhausted(resetsAt: ServerInstant(milliseconds: 20_001 * 86_400_000)))
        #expect(nextDay == .charged(remaining: 999))
    }

    /// Reads are counted in one row per client, account, tool, conversation and hour, its count raised by each call's
    /// own write; a new hour or conversation starts a row.
    @Test func readsAreCountedInOneRowPerHour() async throws {
        // Arrange
        let store = try await Self.store("counted").store
        let record = ActivityRecord(client: Self.client, account: GrantWorld.alice, tool: "read_messages", outcome: .counted, operation: nil, at: Self.noon)
        let later = ActivityRecord(
            client: Self.client, account: GrantWorld.alice, tool: "read_messages", outcome: .counted, operation: nil,
            at: ServerInstant(milliseconds: Self.noon.milliseconds + 3_600_000))

        // Act
        for _ in 0..<3 {
            try await store.countActivity(record, aggregate: ActivityAggregate(record, conversation: "aa"))
        }
        try await store.countActivity(record, aggregate: ActivityAggregate(record, conversation: "bb"))
        try await store.countActivity(later, aggregate: ActivityAggregate(later, conversation: "aa"))
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(rows.map(\.count) == [3, 1, 1])
        #expect(rows.allSatisfy { $0.outcome == .counted && $0.tool == "read_messages" })
    }

    /// A listed row keeps its outcome, and its sealed detail is bound to its own seq.
    @Test func listedRowDetailIsSealedForItsOwnSeq() async throws {
        // Arrange
        let store = try await Self.store("listed").store
        let sealing = TestSealing(accounts: [GrantWorld.alice])
        let keys = AccessKeyring(account: GrantWorld.alice, source: sealing)
        let record = ActivityRecord(
            client: Self.client, account: GrantWorld.alice, tool: "send_message", outcome: .failed(code: "rate_limited"), operation: nil, at: Self.noon)

        // Act
        let seq = try await store.appendActivity(record) { seq throws(StoreFailure) in
            try keys.seal(Array("!room:example.org".utf8), column: .activityDetail, rowKey: Array(String(seq).utf8))
        }
        let row = try #require(try await store.activity(after: 0, limit: 1).first)
        let detail = try #require(row.detail)

        // Assert
        #expect(row.outcome == .failed(code: "rate_limited"))
        #expect(try keys.unseal(detail, column: .activityDetail, rowKey: Array(String(seq).utf8)) == Array("!room:example.org".utf8))
        #expect(throws: StoreFailure.self) { try keys.unseal(detail, column: .activityDetail, rowKey: Array(String(seq + 1).utf8)) }
    }

    /// AA-T12's activity bounds at their edges: at most 2,000 account-less rows, oldest first, and at most 10,000 rows
    /// of one account, pruned at that account's own 256th insert even while another account's inserts take every other
    /// seq (the old check on the shared seq skipped an account whose rows never landed on a multiple of 256).
    @Test func activityBoundsHoldAtTheirEdges() async throws {
        // Arrange
        let accountless = ActivityRecord(client: Self.client, account: nil, tool: "send_message", outcome: .refused(code: "client_not_approved"), operation: nil, at: nil)
        let alice = ActivityRecord(client: Self.client, account: GrantWorld.alice, tool: "send_message", outcome: .succeeded, operation: nil, at: Self.noon)
        let bob = ActivityRecord(client: Self.client, account: GrantWorld.bob, tool: "send_message", outcome: .succeeded, operation: nil, at: Self.noon)
        let opened = try await Self.store("bounds")
        let store = opened.store
        try await SeedActivity.seed(
            opened.paths, accountless: AgentStatusStore.maximumAccountlessActivity, accountRows: AgentStatusStore.maximumActivityPerAccount + 9,
            aliceInserts: AgentStatusStore.activityPruneInterval - 1)

        // Act
        let firstSeq = try await store.appendActivity(accountless)
        let accountlessAfter = try await store.activityCount(of: nil)
        _ = try await store.appendActivity(bob)
        let seq = try await store.appendActivity(alice)
        let aliceAfter = try await store.activityCount(of: GrantWorld.alice)

        // Assert
        #expect(accountlessAfter == AgentStatusStore.maximumAccountlessActivity)
        #expect(seq % AgentStatusStore.activityPruneInterval != 0)
        #expect(firstSeq < seq)
        #expect(aliceAfter == AgentStatusStore.maximumActivityPerAccount)
    }

    /// The 90-day bound (11) at its edge: at an account's check, a row older than 90 days of the account's homeserver
    /// time goes and a row exactly 90 days old stays.
    @Test func rowsOlderThanNinetyDaysGoAtTheAccountsCheck() async throws {
        // Arrange
        let opened = try await Self.store("age")
        let store = opened.store
        let retention = AgentStatusStore.activityRetention
        let record = { (at: Int64) in
            ActivityRecord(client: Self.client, account: GrantWorld.alice, tool: "send_message", outcome: .succeeded, operation: nil, at: ServerInstant(milliseconds: at))
        }
        _ = try await store.appendActivity(record(Self.noon.milliseconds - retention - 1))
        _ = try await store.appendActivity(record(Self.noon.milliseconds - retention))
        try await SeedActivity.setInserts(opened.paths, alice: AgentStatusStore.activityPruneInterval - 1)

        // Act
        _ = try await store.appendActivity(record(Self.noon.milliseconds))
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(rows.map(\.at) == [ServerInstant(milliseconds: Self.noon.milliseconds - retention), Self.noon])
    }

    /// The rows of an account that left the registry go at the next agent start (11); the registered account's rows
    /// and the account-less rows stay.
    @Test func departedAccountsRowsGoAtTheNextStart() async throws {
        // Arrange
        let store = try await Self.store("departed").store
        for account in [GrantWorld.alice, GrantWorld.bob] {
            _ = try await store.appendActivity(
                ActivityRecord(client: Self.client, account: account, tool: "send_message", outcome: .succeeded, operation: nil, at: Self.noon))
        }
        _ = try await store.appendActivity(
            ActivityRecord(client: Self.client, account: nil, tool: "send_message", outcome: .refused(code: "client_not_approved"), operation: nil, at: nil))

        // Act
        try await store.startActivityLog(registered: [GrantWorld.alice])
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(rows.map(\.account) == [GrantWorld.alice, nil])
    }

    /// A command's quotas are charged together (5.4): when one of them is spent nothing is charged, and a refund gives
    /// back what a batch took on its day.
    @Test func chargesOfOneCommandAreTakenTogetherOrNotAtAll() async throws {
        // Arrange
        let store = try await Self.store("batch").store
        let conversation = { (amount: Int64) in
            QuotaCharge(client: Self.client, account: GrantWorld.alice, quota: .newConversations, amount: amount, limit: 10, at: Self.noon)
        }
        _ = try await store.chargeAccessQuota(conversation(10))
        _ = try await store.chargeAccessQuota(Self.send(5))

        // Act
        let refused = try await store.chargeAccessQuotas([Self.send(1), conversation(1)])
        let sendsAfterRefusal = try await store.accessQuotaUse(client: Self.client, account: GrantWorld.alice, quota: .sends, at: Self.noon)
        let charged = try await store.chargeAccessQuotas([Self.send(1), Self.send(1)])
        let sendsAfterCharge = try await store.accessQuotaUse(client: Self.client, account: GrantWorld.alice, quota: .sends, at: Self.noon)
        try await store.refundAccessQuotas([Self.send(2)])
        let sendsAfterRefund = try await store.accessQuotaUse(client: Self.client, account: GrantWorld.alice, quota: .sends, at: Self.noon)

        // Assert
        #expect(refused == .exhausted(resetsAt: ServerInstant(milliseconds: 20_001 * 86_400_000)))
        #expect(sendsAfterRefusal == 5)
        #expect(charged == .charged)
        #expect(sendsAfterCharge == 7)
        #expect(sendsAfterRefund == 5)
    }

    /// A clear request is applied once: its rows below the bound go and an entry says the history was cleared, a second
    /// apply changes nothing; Forget All Apps deletes requests, quotas and activity, leaving only the entry that says so.
    @Test func controlRequestsAreAppliedOnce() async throws {
        // Arrange
        let store = try await Self.store("apply").store
        let record = ActivityRecord(client: Self.client, account: GrantWorld.alice, tool: "send_message", outcome: .succeeded, operation: nil, at: Self.noon)
        for _ in 0..<4 {
            _ = try await store.appendActivity(record)
        }
        let file = try await store.fileID()
        let clear = ControlRequest(id: ControlRequestID.random(), action: .clearActivity(file: file, beforeSeq: 3), generation: 1, macs: [:])
        let forget = ControlRequest(id: ControlRequestID.random(), action: .forgetAll(file: file), generation: 2, macs: [:])
        _ = try await store.chargeAccessQuota(Self.send(5))

        // Act
        let first = try await store.applyControl(clear, covered: [GrantWorld.alice], accountless: true)
        let again = try await store.applyControl(clear, covered: [GrantWorld.alice], accountless: true)
        let afterClear = try await store.activity(after: 0, limit: 10).map(\.outcome)
        let forgot = try await store.applyControl(forget, covered: [GrantWorld.alice], accountless: true)
        let afterForget = try await store.activity(after: 0, limit: 10)
        let quota = try await store.accessQuotaUse(client: Self.client, account: GrantWorld.alice, quota: .sends, at: Self.noon)

        // Assert
        #expect([first, again, forgot] == [.applied, .alreadyApplied, .applied])
        #expect(afterClear == [.succeeded, .succeeded, .historyCleared])
        #expect(afterForget.map(\.outcome) == [.appsForgotten])
        #expect(quota == 0)
        #expect(try await store.controlApplied(clear.id))
    }

    /// A torn `agent.sqlite` is recreated, and the agent's first write is the one `history_reset` row.
    @Test func recreatedFileStartsWithTheHistoryResetRow() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "reset"))
        try FileManager.default.createDirectory(at: paths.agentStore.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8_192).write(to: paths.agentStore)

        // Act
        let store = try await AgentStatusStore.open(paths, profile: .host)
        try await store.recordHistoryResetIfDue()
        try await store.recordHistoryResetIfDue()
        let rows = try await store.activity(after: 0, limit: 10)

        // Assert
        #expect(store.opening == .recreated)
        #expect(rows.map(\.outcome) == [.historyReset])
    }
}

/// A store and its root.
private struct OpenedAgentStore {
    /// The root.
    let paths: FabricPaths
    /// The store.
    let store: AgentStatusStore
}

/// Bulk inserts of activity rows, one statement each, as many inserts would leave them.
private enum SeedActivity: StoreStatement {
    /// Account-less refusals.
    case accountless
    /// Alice's rows.
    case account

    /// How many.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .accountless:
            """
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
            INSERT INTO access_activity (client_key, tool, outcome) SELECT zeroblob(16), 'send_message', 'refused:client_not_approved' FROM n
            """
        case .account:
            """
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
            INSERT INTO access_activity (at, client_key, account_key, tool, outcome)
            SELECT 1728000000000, zeroblob(16), CAST('11111111111111111111111111111111' AS BLOB), 'send_message', 'succeeded' FROM n
            """
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }

    /// Inserts `accountless` account-less rows, then `accountRows` rows of alice, and sets alice's insert count to
    /// `aliceInserts`, on a connection of the test's own.
    static func seed(_ paths: FabricPaths, accountless: Int, accountRows: Int, aliceInserts: Int64) async throws {
        let database = try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: try SchemaModuleSet.agentStatus, profile: .host).database
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SeedActivity.accountless, Int64(accountless))
            try txn.execute(SeedActivity.account, Int64(accountRows))
            try txn.execute(SeedInserts.alice, aliceInserts)
        }
    }

    /// Sets alice's insert count to `alice`.
    static func setInserts(_ paths: FabricPaths, alice: Int64) async throws {
        let database = try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: try SchemaModuleSet.agentStatus, profile: .host).database
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SeedInserts.alice, alice)
        }
    }
}

/// Sets alice's insert count, as that many inserts would leave it.
private enum SeedInserts: StoreStatement {
    /// Alice's count.
    case alice

    /// The count.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_activity_inserts (account_key, inserts) VALUES (CAST('11111111111111111111111111111111' AS BLOB), ?)
        ON CONFLICT (account_key) DO UPDATE SET inserts = excluded.inserts
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}
