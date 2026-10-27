import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Membership requests repeated after a lost response, against tuwunel through the fault proxy (backbone 4.5): the
/// server refuses a repeat whose effect already happened with `M_FORBIDDEN`, the code of a real refusal too, so the
/// member event read back decides between "already in that membership" and a failure the user sees; a refused own
/// leave stands the same way.
@Suite(.scratchDirectory)
struct MembershipRetryTests {
    /// The proxy forwards Alice's kick of Bob and drops the response; the repeated kick is refused because Bob has
    /// already left, and the intent succeeds instead of showing the user a failure.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func kickRepeatedAfterLostResponseCountsAsDone() async throws {
        try await EngineFixture.with(suite: "w71-kick-retry") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.createRoom(name: "Kick retry", encrypted: false, invite: [bob.account.userID])
            try await bob.join(room)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .post, path: "/kick$"), .dropAfterForward, times: 1)
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcome = try await owner.running { _ in
                let kick = try await owner.submit(MembershipCommand(room: room, action: .kick(bob.account.userID)), lane: .serial(.room(room)))
                return try await owner.settled(kick, "the kick settles", timeout: .seconds(90))
            }
            await owner.release()
            let kicks = try await fixture.net.proxy.log().filter { $0.method == "POST" && $0.path.hasSuffix("/kick") }
            let server = try await fixture.joinedMembers(of: room)

            // Assert
            #expect(outcome == .gone)
            #expect(kicks.count == 2)
            #expect(kicks.last?.status == 403)
            #expect(server == [fixture.alice.rawValue])
        }
    }

    /// An unban of Bob, who is joined and not banned, is refused with `M_FORBIDDEN`; the member event read back
    /// states `join`, not the requested `leave`, so the refusal stands and the intent fails.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func unbanOfMemberWhoIsNotBannedStillFails() async throws {
        try await EngineFixture.with(suite: "w71-unban-refused") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.createRoom(name: "Unban refused", encrypted: false, invite: [bob.account.userID])
            try await bob.join(room)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcome = try await owner.running { _ in
                let unban = try await owner.submit(MembershipCommand(room: room, action: .unban(bob.account.userID)), lane: .serial(.room(room)))
                return try await owner.settled(unban, "the unban settles", timeout: .seconds(90))
            }
            await owner.release()
            let unbans = try await fixture.net.proxy.log().filter { $0.method == "POST" && $0.path.hasSuffix("/unban") }
            let server = try await fixture.joinedMembers(of: room)

            // Assert
            #expect(outcome == .failed)
            #expect(unbans.map(\.status) == [403])
            #expect(server == [fixture.alice.rawValue, bob.account.userID.rawValue])
        }
    }

    /// A refused own leave (`server_notices.md`): the proxy answers Alice's leave with 403
    /// `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` without forwarding it, as a server that keeps her in its server notices room
    /// does. The member event read back still states `join`, so the refusal stands: the intent fails with that code, the
    /// store keeps the room joined, and the server still lists Alice.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func refusedOwnLeaveStaysJoined() async throws {
        try await EngineFixture.with(suite: "w121-leave-refused") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Server Notices", encrypted: false)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let refusal = ReplacementResponse(
                status: 403, body: .json(["errcode": "M_CANNOT_LEAVE_SERVER_NOTICE_ROOM", "error": "You cannot leave the server notices room"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .post, path: "/leave$"), .replace(refusal, forward: .never), times: 1)
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcome = try await owner.running { _ in
                let leave = try await owner.submit(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room)))
                let settled = try await owner.settled(leave, "the leave settles", timeout: .seconds(90))
                let header = try await owner.intent(leave)
                let reason: ReasonColumn<TerminalReason>? = if case .found(let found) = header { found.terminalReason } else { nil }
                return RefusedLeave(settled: settled, reason: reason)
            }
            let membership = try await owner.read { snapshot throws(StoreFailure) in
                try RoomFacts(account: fixture.alice).ownMembership(of: room, in: snapshot)
            }
            await owner.release()
            let leaves = try await fixture.net.proxy.log().filter { $0.method == "POST" && $0.path.hasSuffix("/leave") }
            let server = try await fixture.joinedMembers(of: room)

            // Assert
            #expect(outcome.settled == .failed)
            #expect(outcome.reason == .known(.rejected(try ErrorCode("M_CANNOT_LEAVE_SERVER_NOTICE_ROOM"))))
            #expect(membership == .known(.joined))
            #expect(leaves.map(\.status) == [403])
            #expect(server == [fixture.alice.rawValue])
        }
    }
}

/// How a refused leave ended.
private struct RefusedLeave: Sendable {
    /// Its settlement.
    let settled: IntentSettlement
    /// Its terminal reason; `nil` when its row is gone.
    let reason: ReasonColumn<TerminalReason>?
}
