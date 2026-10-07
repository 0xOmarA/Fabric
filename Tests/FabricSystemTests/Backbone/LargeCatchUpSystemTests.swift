import FabricCore
import FabricJSON
import FabricNotify
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A large catch-up applied by the agent role in bounded segments and state parts and resumed after kills (backbone
/// 2.1, 2.2; DC 6.3, 6.4; EI 1.14; C18, C25, C53; attacks R1-P1, R1-P2, R1-P3). Its budgets are
/// `LargeCatchUpBudgetTests`, which runs from a release build, where crash points do nothing.
@Suite(.serialized, .scratchDirectory)
struct LargeCatchUpSystemTests {
    /// BB-A22 (moved here from W6.1: it needs the agent role, the watchdog, the ledger and the poster) over
    /// `LargeCatchUp`'s catch-up, every continuation delivered with `rooms` ahead of `to_device` and `account_data`. The
    /// first agent is killed after segment 2 and the second after its first state part of the join (between two state
    /// parts), and after each kill the stored position is the one from before the catch-up (it advances only with the
    /// final segment); the third applies everything: the newest of nio's messages decrypt with the keys of the same
    /// response, no event is placed twice in any of the 1,500 rooms or nio's room, and the joined room holds its 40,000
    /// members. Then the agent is killed, possibly while it still posts the catch-up's notifications, and an app host
    /// owns (the agent role never bootstraps, DC 6.5; the kill keeps this phase apart from the agent's yield, whose wait
    /// is the Budget suite's) and runs the bootstrap, whose chunks the proxy inflates so the five encrypted rooms hold
    /// 5,000 members each: every plan row ends `done` and each room holds its members. Across the three agents (two of
    /// them killed mid-response) and the app, the muted room's messages are never presented while other rooms' are, and
    /// no message is presented to the user twice: no two adds that alert carry the same identifier and text. A silent add
    /// that repeats one replaces the notification in place; PN 1.8 expects none, and this test does not count them.
    /// That those members are applied in state parts of bounded transactions, and the app launch during the join with
    /// its conditional budget, are wall-clock budgets, which run from the release build in `LargeCatchUpBudgetTests`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(120)))
    func largeCatchUpIsAppliedInBoundedSegmentsAndResumesAfterKill() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let catchUp = try await LargeCatchUp.prepare(scenario)
            let account = catchUp.account
            try await CatchUpRooms.roomsFirst(scenario: scenario)

            // Act
            try await CatchUpRooms.inflateJoin(catchUp.joinRoom, members: 40_000, scenario: scenario)
            let segmentKill = try await scenario.launch(.agent, crashPoints: [CrashPointRule(name: "sync.afterSegment", index: .exactly(2), action: .terminate)])
            let killedAfterSegment = try await segmentKill.waitForCrashPoint(timeout: .seconds(600))
            let afterSegmentKill = try await CatchUpRooms.storedToken(of: account, scenario: scenario)
            try await CatchUpRooms.inflateJoin(catchUp.joinRoom, members: 40_000, scenario: scenario)
            let partKill = try await scenario.launch(.agent, crashPoints: [CrashPointRule(name: "sync.afterStatePart", index: .any, action: .terminate)])
            let killedAfterPart = try await partKill.waitForCrashPoint(timeout: .seconds(600))
            let afterPartKill = try await CatchUpRooms.storedToken(of: account, scenario: scenario)
            try await CatchUpRooms.inflateJoin(catchUp.joinRoom, members: 40_000, scenario: scenario)
            let last = try await scenario.launch(.agent)
            try await last.waitForOwning(account.key)
            try await catchUp.waitUntilApplied(by: last, scenario: scenario)
            let timelines = try await CatchUpRooms.timelines(of: catchUp.rooms, account: account, through: last)
            let encryptedTimeline = try await last.timeline(of: catchUp.encrypted, account: account.key)
            let joined = try await last.probe("room", account: account.key, room: catchUp.joinRoom).decode(Int64.self, at: "joined")
            try await CatchUpRooms.inflateBootstrap(catchUp.bootstrapRooms, members: 5_000, scenario: scenario)
            try await last.kill()
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            let plan = try await CatchUpRooms.waitUntilBootstrapped(catchUp.bootstrapRooms, members: 5_000, account: account, through: app)
            let bootstrapped = try await CatchUpRooms.joinedCounts(of: catchUp.bootstrapRooms, account: account, through: app)
            let messageAdds = try NotificationJournal(file: scenario.center).adds().filter(CatchUpRooms.isCatchUpMessage)
            let mutedAdds = messageAdds.filter { $0.content.body.contains("room 0 message") }
            let alertingAdds = messageAdds.filter(NotificationJournal.alerts)

            // Assert
            #expect(killedAfterSegment)
            #expect(killedAfterPart)
            #expect(catchUp.before != nil)
            #expect(afterSegmentKill == catchUp.before)
            #expect(afterPartKill == catchUp.before)
            #expect(joined >= 40_000)
            #expect(mutedAdds.isEmpty)
            #expect(messageAdds.count > mutedAdds.count)
            #expect(Set(alertingAdds.map(NotificationPresentation.init)).count == alertingAdds.count)
            #expect(timelines.count == catchUp.rooms.count)
            #expect(timelines.allSatisfy { Set($0.map(\.event)).count == $0.count })
            #expect(Set(encryptedTimeline.map(\.event)).count == encryptedTimeline.count)
            #expect(!plan.isEmpty)
            #expect(plan.allSatisfy { $0 == CatchUpRooms.planDone })
            #expect(bootstrapped.count == 5)
            #expect(bootstrapped.allSatisfy { $0 >= 5_000 })
        }
    }
}

/// One presentation as the shared notification center journals it: the identifier and the text. A notification
/// presented a second time after a re-applied segment repeats both; an update of a notification changes its text.
struct NotificationPresentation: Hashable {
    /// The request identifier.
    let identifier: String
    /// The body.
    let body: String

    /// The presentation of an add.
    init(_ request: PresenterRequest) {
        identifier = request.identifier.rawValue
        body = request.content.body
    }
}

extension CatchUpRooms {
    /// Whether an add presents one of the catch-up's room messages (`room <i> message <k>`).
    static func isCatchUpMessage(_ request: PresenterRequest) -> Bool {
        request.content.body.contains("room ") && request.content.body.contains(" message ")
    }

    /// `bootstrap_plan.state` of a room whose snapshot is applied.
    static let planDone: Int64 = 3

    /// Waits until `host`'s bootstrap plan has no row left to run and each of `rooms` holds `members` joined members;
    /// returns the plan's states.
    static func waitUntilBootstrapped(_ rooms: [RoomId], members: Int64, account: SystemAccount, through host: SystemHost) async throws -> [Int64] {
        try await eventuallyFinds("the bootstrap is applied", timeout: .seconds(1_800), interval: .seconds(2)) {
            let states = try await host.probe("bootstrapPlan", account: account.key).decode([Int64].self, at: "states")
            guard !states.isEmpty, states.allSatisfy({ $0 == planDone }) else {
                return nil
            }
            return try await joinedCounts(of: rooms, account: account, through: host).allSatisfy { $0 >= members } ? states : nil
        }
    }

    /// The joined-member count of each of `rooms`.
    static func joinedCounts(of rooms: [RoomId], account: SystemAccount, through host: SystemHost) async throws -> [Int64] {
        var counts: [Int64] = []
        for room in rooms {
            counts.append(try await host.probe("room", account: account.key, room: room).decode(Int64.self, at: "joined"))
        }
        return counts
    }
}
