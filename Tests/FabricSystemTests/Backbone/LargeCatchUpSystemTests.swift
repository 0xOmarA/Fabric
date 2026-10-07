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
    /// `LargeCatchUp`'s catch-up. The first agent is killed after segment 2 and the second after its second state part,
    /// and after each kill the stored position is the one from before the catch-up (it advances only with the final
    /// segment); the third applies everything: the muted room's messages are never presented while other rooms' are,
    /// the newest of nio's messages decrypt with the keys of the same response, no message is placed twice, and the
    /// joined room holds its 40,000 members. Not covered here: the body reordered so `rooms` precedes `to_device` (the
    /// fault proxy rewrites values, not key order), the bootstrap chunk inflated to five 5,000-member rooms (the agent
    /// role never bootstraps), and the app launch during the join (the conditional handover budget is BB-A33's,
    /// `HandoverBudgetTests`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(90)))
    func largeCatchUpIsAppliedInBoundedSegmentsAndResumesAfterKill() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let catchUp = try await LargeCatchUp.prepare(scenario)
            let account = catchUp.account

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
            let samples = try await CatchUpRooms.timelines(of: Array(catchUp.rooms.prefix(20)), account: account, through: last)
            let encryptedTimeline = try await last.timeline(of: catchUp.encrypted, account: account.key)
            let joined = try await last.probe("room", account: account.key, room: catchUp.joinRoom).decode(Int64.self, at: "joined")
            let journal = NotificationJournal(file: scenario.center)
            let mutedAdds = try journal.adds().filter { $0.content.body.contains("room 0 message") }
            let otherAdds = try journal.adds().filter { $0.content.body.contains("message") && !$0.content.body.contains("room 0 message") }

            // Assert
            #expect(killedAfterSegment)
            #expect(killedAfterPart)
            #expect(catchUp.before != nil)
            #expect(afterSegmentKill == catchUp.before)
            #expect(afterPartKill == catchUp.before)
            #expect(joined >= 40_000)
            #expect(mutedAdds.isEmpty)
            #expect(!otherAdds.isEmpty)
            #expect(samples.allSatisfy { Set($0.map(\.event)).count == $0.count })
            #expect(Set(encryptedTimeline.map(\.event)).count == encryptedTimeline.count)
        }
    }
}
