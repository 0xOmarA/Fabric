import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Joining a room by its alias against tuwunel through the fault proxy (DC 9.9, M4): the alias resolves to a room
/// ID first, the join queues once per room however the user got there, and a join the gateway answered 504 after
/// the server had done it still ends joined.
@Suite(.scratchDirectory)
struct AliasJoinIntegrationTests {
    /// Bob publishes a room under an alias; Alice resolves it, joins by ID through the servers the resolution named
    /// with the proxy answering the first join 504 after forwarding it, and clicks "join" twice: she ends joined
    /// once, the room list holds one entry for it, the server counts one membership, and joining by the alias
    /// again finds the room already joined and queues nothing.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func aliasJoinNoDuplicateAndJoin504StillJoins() async throws {
        try await EngineFixture.with(suite: "w122-alias-join") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let bob = try await fixture.net.instance.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(instance: fixture.net.instance)
            let room = try await executor.expect(
                CreateRoom(request: CreateRoomRequest(visibility: .public, roomAliasName: "bobs-lounge", name: "Bob's Lounge", preset: .publicChat)), as: bob
            ).roomId
            let alias = try RoomAlias("#bobs-lounge:\(fixture.net.instance.serverName)")
            let reader = DirectoryReader(device: owner.own, sender: fixture.net.coordinator)
            _ = try await fixture.net.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/join/"),
                .replace(ReplacementResponse(status: 504, body: .text("<html><body>504 Gateway Time-out</body></html>"), contentType: "text/html"), forward: .after),
                times: 1)

            // Act
            let outcome = try await owner.running { _ in
                let resolved = try await reader.resolve(alias)
                let plan = try await owner.read { snapshot throws(StoreFailure) in try AliasJoin.plan(resolved, from: alias, in: snapshot) }
                guard case .join(let command) = plan else {
                    throw AliasJoinTestFailure.noJoinPlanned
                }
                let clicks = [
                    try await owner.submit(command, lane: .serial(.room(command.room))), try await owner.submit(command, lane: .serial(.room(command.room))),
                ]
                var settlements: [IntentSettlement] = []
                for click in clicks {
                    settlements.append(try await owner.settled(click, "the join settles", timeout: .seconds(90)))
                }
                try await eventually("the store shows Alice joined", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) } == 1
                }
                let again = try await owner.read { snapshot throws(StoreFailure) in try AliasJoin.plan(resolved, from: alias, in: snapshot) }
                return AliasJoinOutcome(resolved: resolved, plan: plan, settlements: settlements, again: again, listed: try await owner.listedRooms())
            }
            await owner.release()
            let joined = try await fixture.joinedRooms()
            let members = try await fixture.joinedMembers(of: room)
            let joinPosts = try await fixture.net.proxy.counters().requests.filter { $0.key.hasPrefix("POST /_matrix/client/v3/join/") }.values.reduce(0, +)

            // Assert
            #expect(outcome.resolved.room == room)
            #expect(outcome.resolved.servers == [try ServerName(fixture.net.instance.serverName)])
            #expect(outcome.plan == .join(MembershipCommand(room: room, action: .join(via: [try ServerName(fixture.net.instance.serverName)]))))
            #expect(!outcome.settlements.contains(.failed) && !outcome.settlements.contains(.parked))
            #expect(outcome.again == .alreadyJoined(room))
            #expect(outcome.listed.filter { $0 == room }.count == 1)
            #expect(joined.filter { $0 == room.rawValue }.count == 1)
            #expect(members.contains(fixture.alice.rawValue))
            #expect(joinPosts >= 2)
        }
    }
}

/// What the alias-join test saw.
private struct AliasJoinOutcome: Sendable {
    /// What the alias resolved to.
    let resolved: ResolvedAlias
    /// The plan before the join.
    let plan: AliasJoinPlan
    /// How each click's intent ended.
    let settlements: [IntentSettlement]
    /// The plan after the join.
    let again: AliasJoinPlan
    /// The room list at the end.
    let listed: [RoomId]
}

/// Why the alias-join test could not go on.
private enum AliasJoinTestFailure: Error {
    /// The resolved room needed no join before the test joined it.
    case noJoinPlanned
}
