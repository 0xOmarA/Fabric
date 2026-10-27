import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Every writer that can first place an event, racing the long poll (PN 1.7.3 "the one rule", 1.7.7; PN-S45 to
/// PN-S47; attacks R1-IC-01, R1-B14): each mention is a candidate and a notification exactly once, whichever writer
/// placed it.
@Suite(.serialized, .scratchDirectory)
struct PlacementRaceSystemTests {

    /// PN-S47. The user paginates an old room's history back (150 messages sent before the user joined, behind the gap
    /// of the join's limited batch; the host's `paginate` line), and DC evicts a range of it (the host's `evict` line: a
    /// 1-byte budget, the newest 20 events kept, every room evictable, DC 16), while a notification gap fill pending in
    /// another room (30 messages while offline, a mention among the ten behind the reconnecting batch's gap, its
    /// `/messages` request held in flight) waits. The user paginates the evicted range back again: none of the history
    /// gets a candidate (it lies below the horizon the eviction moved, PN 1.7.3); the other room's pending fill is never
    /// evicted, keeps its work, and once its page goes through it notifies its mention exactly once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func evictedAndRepaginatedHistoryNeverNotifies() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("evict", through: app)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let store = StoreRows(account, in: scenario)
            let old = try await scenario.historyRoom(named: "Old", by: bob.account, members: [carol], invited: account.user)
            var history: [EventId] = []
            for index in 0..<150 {
                history.append(try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": .string(BurstText.text("old-s47", index))], to: old, as: bob.account))
            }
            try await scenario.join(old, as: account)
            try await scenario.waitForJoined([old], account: account, through: app)
            try await eventually("the join's gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) { try store.gapWork(in: old).isEmpty }
            try await app.command("paginate", ["account": .string(account.key.rawValue), "room": .string(old.rawValue), "pages": 10])
            try await scenario.waitForPlaced(history, account: account, through: app, timeout: .seconds(120))
            let other = try await scenario.groupRoom(named: "Other", by: bob.account, members: [account.user, carol])
            try await scenario.waitForJoined([other], account: account, through: app)
            let network = try await Offline.begin(scenario, account: account, through: app) {
                try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": "flush-s47"], to: other, as: bob.account)
            }
            var offline: [EventId] = []
            for index in 0..<30 {
                let body = BurstText.text("other-s47", index)
                let content: JSONValue =
                    index == 3
                    ? ["msgtype": "m.text", "body": .string("\(account.user.userID.rawValue) \(body)"), "m.mentions": ["user_ids": [.string(account.user.userID.rawValue)]]]
                    : ["msgtype": "m.text", "body": .string(body)]
                offline.append(try await scenario.sendDirect("m.room.message", content, to: other, as: bob.account))
            }
            let fill = try await scenario.proxy.addRule(ProxyMatch(path: "/messages$"), .hold(name: "s47-fill", until: .release), times: 1)
            try await network.end(waking: [app])
            try await eventually("the other room's fill is held in flight", timeout: .seconds(60), interval: .milliseconds(50)) {
                let held = !(try await scenario.proxy.pending().holds.isEmpty)
                return try held && !store.gapWork(in: other).isEmpty
            }
            let otherPlacedBefore = try store.placedCount(of: offline)

            // Act
            let eviction = try await app.command(
                "evict", ["account": .string(account.key.rawValue), "budgetBytes": 1, "keptNewestEvents": 20, "everyRoom": true])
            let historyPlacedAfterEviction = try store.placedCount(of: history)
            let otherPlacedAfterEviction = try store.placedCount(of: offline)
            let fillPendingAfterEviction = try !store.gapWork(in: other).isEmpty
            let pages = try await app.command("paginate", ["account": .string(account.key.rawValue), "room": .string(old.rawValue), "pages": 10])
            try await scenario.waitForPlaced(history, account: account, through: app, timeout: .seconds(120))
            try await scenario.proxy.removeRule(fill)
            _ = try await scenario.proxy.release(name: "s47-fill")
            try await scenario.waitForPlaced(offline, account: account, through: app, timeout: .seconds(120))
            let mention = try await CenterRecords(file: scenario.center).waitForEvents([BurstText.text("other-s47", 3)], timeout: .seconds(120))
            try await eventually("the other room's gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) { try store.gapWork(in: other).isEmpty }

            // Assert
            #expect(try eviction.decode(Int64.self, at: "chunks") > 0)
            #expect(historyPlacedAfterEviction < 150)
            #expect(otherPlacedAfterEviction == otherPlacedBefore)
            #expect(fillPendingAfterEviction)
            #expect(try pages.member("demands").elements().contains { ((try? $0.decode(Int64.self, at: "placed")) ?? 0) > 0 })
            #expect(try store.candidateCount(of: history) == 0)
            #expect(try store.candidateCount(of: [offline[3]]) == 1)
            #expect(mention[BurstText.text("other-s47", 3)]?.identifiers.count == 1)
        }
    }
}

extension SystemScenario {
    /// A plain group room `creator` creates with `members` joined and `invited` invited but not joined, so messages sent
    /// before `invited` joins are history its store has never held (PN-S47).
    func historyRoom(named name: String, by creator: TestAccount, members: [TestAccount], invited: TestAccount) async throws -> RoomId {
        let room = try await groupRoom(named: name, by: creator, members: members)
        _ = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(invited.userID.rawValue)]), as: creator
        ).requiring(status: 200..<300, path: "invite")
        return room
    }
}
