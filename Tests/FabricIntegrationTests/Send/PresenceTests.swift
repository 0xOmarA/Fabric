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

/// The presence the user chooses against tuwunel (DC 12.1 `sync.presence`, `presence.yaml`, `presence.md`): the
/// oracles are tuwunel's own answer to `GET /presence/{userId}/status` and nio, whose `get_presence` reads it as Bob,
/// and the proxy, which counts the `PUT`s Fabric sent.
@Suite(.scratchDirectory)
struct PresenceTests {
    /// With `/sync` off, so nothing but the `sync.presence` intent can change Alice's presence, her choice of
    /// `unavailable` and then `offline` each reaches the server: Fabric's `GetPresence` and Bob's nio read both
    /// values back in turn, and the proxy saw exactly two presence `PUT`s, both answered 200. With sync off the wait for
    /// each intent to settle fails at once if the work goes idle with it still live.
    @Test
    func chosenPresenceIsPublishedAndReadBackFromTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let room = try await fixture.createRoom(name: "Presence", invite: [bob.account.userID])
            try await bob.join(room)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let logStart = (try await fixture.net.proxy.log().last?.index ?? -1) + 1
            let alice = fixture.alice
            let reader = PresenceReader(sender: setup.sender, account: fixture.net.account, user: alice)

            // Act
            let observed = try await owner.running(sync: .off) { _ in
                var reads: [ObservedPresence] = []
                for choice in [OwnPresence.unavailable, .offline] {
                    try await owner.submit(SetPresenceCommand(presence: choice), lane: .independent)
                    _ = try await owner.untilCommitted("the presence intent settles") { snapshot throws(StoreFailure) -> Bool? in
                        try snapshot.query(LiveIntentsOfKind.live, "sync.presence%").isEmpty ? true : nil
                    }
                    reads.append(ObservedPresence(fabric: try await reader.read(), nio: try await bob.presence(of: alice)))
                }
                return reads
            }
            await owner.release()
            let puts = try await fixture.net.proxy.finishedLog(since: logStart) { $0.method == "PUT" && $0.path.contains("/presence/") }
            await bob.stop()

            // Assert
            #expect(observed.map(\.fabric) == [.unavailable, .offline])
            #expect(observed.map(\.nio) == ["unavailable", "offline"])
            #expect(puts.count == 2)
            #expect(puts.allSatisfy { $0.progress == .finished && $0.status == 200 })
        }
    }
}

/// What each oracle read after one of Alice's choices.
private struct ObservedPresence: Sendable {
    /// Fabric's `GetPresence` for Alice, as Alice.
    let fabric: GetPresenceResponsePresence
    /// nio's `get_presence` for Alice, as Bob.
    let nio: String
}

/// Reads one user's presence through Fabric's own endpoint.
private struct PresenceReader: Sendable {
    /// The coordinator the request goes through.
    let sender: any RequestSender
    /// The account it is sent for.
    let account: AccountKey
    /// The user whose presence is read.
    let user: UserId

    /// The presence tuwunel reports now.
    func read() async throws -> GetPresenceResponsePresence {
        try await sender.send(GetPresence(userId: user), scope: .account(account), options: SendOptions(trace: TraceID.random())).value.presence
    }
}

/// The presence command of `ext_sync_presence.py`.
extension NioPeer {
    /// The presence the server reports for `user`, read by nio.
    func presence(of user: UserId) async throws -> String {
        try await peer.send("ext_sync_get_presence", ["user_id": .string(user.rawValue)]).decode(String.self, at: "presence")
    }
}
