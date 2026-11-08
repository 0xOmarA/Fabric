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
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Joining a room by its alias against tuwunel through the fault proxy (DC 9.9, M4): the alias resolves to a room
/// ID first, the join queues once per room however the user got there, and a join the gateway answered 504 after
/// the server had done it still ends joined.
///
/// The scenario runs on the fixture's clocks and reads at the owner's commits: the join's retry fires when the test
/// advances the clocks by the retry timer's backoff, and the sync engine stops at a fixed point, once the store holds
/// the room's newest event and the proxy holds the next long poll with no news, so `ScenarioAudit` audits one end state.
@Suite(.scratchDirectory)
struct AliasJoinIntegrationTests {
    /// Bob publishes a room under an alias; Alice resolves it, joins by ID through the servers the resolution named
    /// with the proxy answering the first join 504 after forwarding it, and clicks "join" twice: the first click's join
    /// is retried after the kind's first backoff, both clicks succeed (their rows are gone, as a succeeded join's row
    /// is), she ends joined once, the room list holds one entry for it, the server counts one membership, the server was
    /// asked to join exactly three times (the forwarded join the gateway answered 504, its retry, and the second click's
    /// effect-idempotent join on the room's lane), and joining by the alias again finds the room already joined and
    /// queues nothing. A click that does not succeed ends the reads of the settlements: its failed head holds the
    /// room's lane (C54), so the next click never runs.
    @Test
    func aliasJoinNoDuplicateAndJoin504StillJoins() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let bob = try await fixture.net.server.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(server: fixture.net.server)
            let lounge = fixture.net.server.name("bobs-lounge")
            let room = try await executor.expect(
                CreateRoom(request: CreateRoomRequest(visibility: .public, roomAliasName: lounge, name: "Bob's Lounge", preset: .publicChat)), as: bob
            ).roomId
            let alias = try RoomAlias("#\(lounge):\(fixture.net.server.serverName)")
            let reader = DirectoryReader(device: owner.own, sender: fixture.net.coordinator)
            let backoff = RetryPolicy.backoff(profile: MembershipKind.profile, attempt: .first, jitter: .none)
            _ = try await fixture.net.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/join/"),
                .replace(ReplacementResponse(status: 504, body: .text("<html><body>504 Gateway Time-out</body></html>"), contentType: "text/html"), forward: .after),
                times: 1)

            // Act
            let outcome = try await owner.running { run in
                _ = try await owner.untilCommitted("the first sync is committed") { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }
                let resolved = try await reader.resolve(alias)
                let plan = try await owner.read { snapshot throws(StoreFailure) in try AliasJoin.plan(resolved, from: alias, in: snapshot) }
                guard case .join(let command) = plan else {
                    throw AliasJoinTestFailure.noJoinPlanned
                }
                let clicks = [
                    try await owner.submit(command, lane: .serial(.room(command.room))), try await owner.submit(command, lane: .serial(.room(command.room))),
                ]
                let retry = try await Self.retryFirstAttempt(of: clicks[0], owner: owner, clocks: fixture.net.clocks)
                var settlements: [IntentSettlement] = []
                for click in clicks {
                    let settlement = try await owner.settledOnCommits(click)
                    settlements.append(settlement)
                    guard settlement == .gone else {
                        break
                    }
                }
                _ = try await owner.untilCommitted("the store shows Alice joined") { snapshot throws(StoreFailure) -> Bool? in
                    try EngineProbes.ownMembership(of: room, snapshot) == 1 ? true : nil
                }
                guard let newestID = try await fixture.serverOrder(of: room).last else {
                    throw AliasJoinTestFailure.emptyRoom
                }
                let newest = try EventId(newestID)
                _ = try await owner.untilCommitted("the room's newest event is placed") { snapshot throws(StoreFailure) -> Bool? in
                    try EngineProbes.placed(newest, in: room, snapshot) ? true : nil
                }
                try await fixture.net.proxy.awaitPending(.waiting, .atLeast(1))
                await run.stopSync()
                let again = try await owner.read { snapshot throws(StoreFailure) in try AliasJoin.plan(resolved, from: alias, in: snapshot) }
                return AliasJoinOutcome(
                    resolved: resolved, plan: plan, retry: retry, settlements: settlements, again: again, listed: try await owner.listedRooms())
            }
            await owner.release()
            let joined = try await fixture.joinedRooms()
            let members = try await fixture.joinedMembers(of: room)
            let joinPosts = try await fixture.net.proxy.counters().requests.filter { $0.key.hasPrefix("POST /_matrix/client/v3/join/") }.values.reduce(0, +)

            // Assert
            #expect(outcome.resolved.room == room)
            #expect(outcome.resolved.servers == [try ServerName(fixture.net.server.serverName)])
            #expect(outcome.plan == .join(MembershipCommand(room: room, action: .join(via: [try ServerName(fixture.net.server.serverName)]))))
            #expect(outcome.retry == .retried(after: backoff))
            #expect(outcome.settlements == [.gone, .gone])
            #expect(outcome.again == .alreadyJoined(room))
            #expect(outcome.listed.filter { $0 == room }.count == 1)
            #expect(joined.filter { $0 == room.rawValue }.count == 1)
            #expect(members.contains(fixture.alice.rawValue))
            #expect(joinPosts == 3)
        }
    }

    /// Waits for the commit of `intent`'s first attempt and, when it left the intent waiting for a retry, advances the
    /// fixture's clocks by the retry timer's delay once they settled, so the retried request goes out. An intent the
    /// first attempt already settled is not advanced: the caller's settlement `#expect` then fails at once.
    private static func retryFirstAttempt(of intent: IntentID, owner: AdminOwner, clocks: ManualTimeSource) async throws -> FirstJoinAttempt {
        let first = try await owner.untilCommitted("the first join attempt is committed") { snapshot throws(StoreFailure) -> FirstJoinAttempt? in
            switch try IntentRecords.header(of: intent, in: snapshot) {
            case .noRow:
                return .settled(.gone)
            case .found(let header):
                if let settlement = AdminOwner.settlement(of: header.state) {
                    return .settled(settlement)
                }
                return header.attempts >= 1 ? .awaitingRetry : nil
            }
        }
        guard case .awaitingRetry = first else {
            return first
        }
        await clocks.settle()
        guard let delay = owner.retryDelay() else {
            return .noRetryTimer
        }
        await clocks.advance(by: delay)
        return .retried(after: delay)
    }
}

/// What followed the first join attempt.
private enum FirstJoinAttempt: Sendable, Equatable {
    /// It failed and the intent waits for its retry.
    case awaitingRetry
    /// The retry timer slept for this long and the test advanced the clocks by it.
    case retried(after: Duration)
    /// It failed, yet no retry timer slept once the clocks settled.
    case noRetryTimer
    /// It settled the intent so.
    case settled(IntentSettlement)
}

/// What the alias-join test saw.
private struct AliasJoinOutcome: Sendable {
    /// What the alias resolved to.
    let resolved: ResolvedAlias
    /// The plan before the join.
    let plan: AliasJoinPlan
    /// What followed the first click's first attempt.
    let retry: FirstJoinAttempt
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
    /// The server listed no event of the room.
    case emptyRoom
}
