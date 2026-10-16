import FabricAPI
import FabricCore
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
/// member event read back decides between "already in that membership" and a failure the user sees.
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
}
