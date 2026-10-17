import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 16's compaction trigger in a running owner (attack R2-PERFORMANCE-07; PLAN W13.1): the system variant of W12.3's
/// unit test, with the job started by the owner's own drain after its commits and the budget set as the user sets it.
@Suite(.serialized, .scratchDirectory)
struct CompactionTriggerSystemTests {
    /// `overLimitCompactionDoesNotRetrigger` (system variant): an agent-role host owns an account with 200 unread
    /// messages from Bob; the user lowers the store budget to one byte (`sync.setStorageSettings`). Nothing is evictable
    /// (the newest 5,000 events of a room stay), so the owner's run ends over budget and records the size it reached.
    /// Twenty more messages, far less than 5% of that size, start no run; once the store has grown 5% past it, the next
    /// run starts, and the size it records is at least 5% above the first (a run on every commit would have recorded a
    /// smaller one). The records are read by the system's `sqlite3` from `compaction_state`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func overLimitCompactionDoesNotRetrigger() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("budget", through: agent)
            let bob = try await scenario.registerUser("bob")
            let room = try await scenario.createRoom(named: "growth", by: bob, inviting: account.user)
            try await scenario.join(room, as: account)
            let traffic = GrowthTraffic(scenario: scenario, room: room, sender: bob, account: account, host: agent)
            try await traffic.send(200, label: "before")
            let store = CompactionRows(StoreRows(account, in: scenario))
            let initial = try store.record()

            // Act
            try await agent.command(
                "storageSettings", ["account": .string(account.key.rawValue), "budgetBytes": 1, "keepAllEncryptedHistory": false])
            let first = try await store.waitForOverBudgetRun(after: initial)
            try await traffic.send(20, label: "small")
            let afterSmallGrowth = try store.record()
            let liveAfterSmallGrowth = try store.liveBytes()
            var batch = 0
            while try store.liveBytes() < first.retriggerSize, batch < 60 {
                try await traffic.send(50, label: "grow\(batch)")
                batch += 1
            }
            let second = try await store.waitForOverBudgetRun(after: first)

            // Assert
            #expect(afterSmallGrowth == first, "a run started before the store grew 5%: \(afterSmallGrowth) after \(first)")
            #expect(liveAfterSmallGrowth < first.retriggerSize)
            #expect(try #require(second.reached) >= first.retriggerSize, "second run at \(second) after \(first)")
            #expect(second.lastRunCommit > first.lastRunCommit)
        }
    }
}

/// Messages Bob sends at the server, stored by the owner before `send` returns.
struct GrowthTraffic: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The room.
    let room: RoomId
    /// The sender.
    let sender: TestAccount
    /// The account that stores them.
    let account: SystemAccount
    /// Its owner.
    let host: SystemHost

    /// Sends `count` messages of about 200 bytes and waits until the newest is placed in the account's store.
    func send(_ count: Int, label: String) async throws {
        var newest: EventId?
        for index in 0..<count {
            let body = "\(label) \(index): " + String(repeating: "growth of the store ", count: 10)
            newest = try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": .string(body)], to: room, as: sender)
        }
        if let newest {
            try await scenario.waitForPlaced([newest], account: account, through: host)
        }
    }
}

/// `compaction_state` and the store's live size, read by the system's `sqlite3` without disturbing the owner.
struct CompactionRows: Sendable {
    /// The account store.
    let rows: StoreRows

    /// Rows of `rows`' store.
    init(_ rows: StoreRows) {
        self.rows = rows
    }

    /// The compaction record now; a store whose job never ran has no row, which reads as the job's initial record (no
    /// run, within budget), as `CompactionRecord.read` does.
    func record() throws -> CompactionRecordRow {
        guard let line = try rows.values("SELECT last_run_commit || '|' || ifnull(over_budget_bytes, '') FROM compaction_state WHERE id = 1").last
        else {
            return CompactionRecordRow(lastRunCommit: 0, reached: nil)
        }
        let parts = line.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, let commit = Int64(parts[0]) else {
            throw HarnessFailure.malformed(what: "compaction_state", reason: line)
        }
        return CompactionRecordRow(lastRunCommit: commit, reached: Int64(parts[1]))
    }

    /// The store's live bytes (`page_count - freelist_count` pages), what the trigger compares with the budget.
    func liveBytes() throws -> Int64 {
        try rows.integer("SELECT (page_count - freelist_count) * page_size FROM pragma_page_count, pragma_freelist_count, pragma_page_size")
    }

    /// Waits for a run recorded after `previous` that ended over budget; returns its record.
    func waitForOverBudgetRun(after previous: CompactionRecordRow, timeout: Duration = .seconds(120)) async throws -> CompactionRecordRow {
        try await eventuallyFinds("a compaction run after commit \(previous.lastRunCommit) ends over budget", timeout: timeout, interval: .milliseconds(100)) {
            let current = try record()
            return current.lastRunCommit > previous.lastRunCommit && current.reached != nil ? current : nil
        }
    }
}

/// One reading of `compaction_state`.
struct CompactionRecordRow: Sendable, Equatable, CustomStringConvertible {
    /// The commit at which the last run finished.
    let lastRunCommit: Int64
    /// The live bytes that run left when it ended over budget.
    let reached: Int64?

    /// The size at which the budget trigger fires again: 5% past `reached` (DC 16).
    var retriggerSize: Int64 {
        let size = reached ?? 0
        return size + size / 20
    }

    /// `run at <commit>, reached <bytes>`.
    var description: String {
        "run at \(lastRunCommit), reached \(reached.map(String.init) ?? "nothing")"
    }
}
