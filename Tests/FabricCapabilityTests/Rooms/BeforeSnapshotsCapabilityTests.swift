import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The first sync is usable before the rooms' snapshots arrive (DC 6.5): the app's listener holds every `/sync` without
/// `since` and the test lets only the first through, the skeleton, so the bootstrap's one snapshot request stays held
/// while Alice uses the app. The list shows her rooms from the skeleton; a room opened then shows its history from the
/// room's own `/messages`, never from a filtered `/sync` of that room; and a message she sends in an encrypted room is
/// sent only after the room's complete member list came from its own `/members`, and Bob's nio decrypts it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BeforeSnapshotsCapabilityTests {
    @Test func listOpenAndEncryptedSendWorkWhileTheSnapshotIsHeld() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plain = try await bob.createRoom(named: "Earlier talk", members: [alice])
            let older = try await bob.sendText("the first of two", to: plain)
            let latest = try await bob.sendText("the second of two", to: plain)
            let secret = try await bob.createRoom(named: "Secret plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .absent), .hold(name: Self.initial, until: .release))
            let mark = try await app.listener.logMark()
            let session = try await app.signIn(alice)
            let skeletons = try await app.listener.release(name: Self.initial)

            // Act
            try await app.settle("both rooms listed from the skeleton") {
                let listed = Set(session.listModel.content.items.map(\.id))
                return listed.contains(plain) && listed.contains(secret)
            }
            let heldWhileListed = try await app.listener.pending().holds
            try await app.open(plain)
            try await app.settle("the earlier message shown from the room's history") {
                (try? app.shownMessages().contains { $0.event == older }) == true
            }
            let shown = try app.shownMessages().map(\.event)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(secret)
            try await app.send("Meet at the usual place")
            try await app.settle("Alice's message decrypted by Bob's nio", untilAsync: {
                (try? await bob.roomEvents(in: secret).contains { $0.sender == alice.userID && $0.decrypted }) == true
            })
            let heldAfterwards = try await app.listener.pending().holds
            let entries = try await app.listener.log(since: mark)

            // Assert
            let initialSyncs = entries.filter { $0.path == "/_matrix/client/v3/sync" && $0.query["since"] == nil }
            let paths = entries.map { $0.path.removingPercentEncoding ?? $0.path }
            let history = paths.filter { $0.hasSuffix("/rooms/\(plain.rawValue)/messages") }
            let members = paths.firstIndex { $0.hasSuffix("/rooms/\(secret.rawValue)/members") }
            let send = paths.indices.first { entries[$0].method == "PUT" && paths[$0].contains("/rooms/\(secret.rawValue)/send/m.room.encrypted/") }
            let atNio = try await bob.roomEvents(in: secret).filter { $0.sender == alice.userID && $0.type == "m.room.message" }
            #expect(skeletons == 1)
            #expect(heldWhileListed == [Self.initial])
            #expect(heldAfterwards == [Self.initial])
            #expect(initialSyncs.count == 2)
            #expect(!history.isEmpty)
            #expect(shown.contains(older) && shown.contains(latest))
            #expect(members != nil)
            #expect(send != nil)
            #expect((members ?? .max) < (send ?? .min))
            #expect(atNio.map(\.decrypted) == [true])
            _ = try await app.listener.release(name: Self.initial)
        }
    }

    /// The name of the hold on every initial sync.
    private static let initial = "initial-sync"
}
