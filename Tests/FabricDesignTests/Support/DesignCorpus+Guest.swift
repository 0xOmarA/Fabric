import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer

/// Row 24 (DESIGN.md 5.2): a guest account on `example.org` in a room that allows guests. The guest is the scene's
/// account, signed in through the window's "Continue as Guest" (`DesignScene.signInAsGuest(named:)`), so this row is
/// built in a scene of its own rather than beside Noor's rows.
extension DesignCorpus {
    /// The guest's name.
    static let guestName = "Visitor"

    /// Seeds row 24 for the guest signed in as `session`: Sam's "Open Lounge", public and open to guests
    /// (`m.room.guest_access` `can_join`), with an invitation the guest accepts through the window's room actions and
    /// Sam's welcome; settles until Fabric's store holds the room under its name, the guest's membership and the
    /// message. The manifest.
    func seedGuest() async throws -> CorpusManifest {
        try await at(CorpusTime.tuesday(hour: 10, minute: 0))
        let guest = session.surface.account.userId
        let room = try await createRoom(
            by: .sam,
            [
                "name": "Open Lounge", "topic": "Anyone may drop in", "preset": "public_chat", "invite": [.string(guest.rawValue)],
                "initial_state": [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]],
            ])
        manifest.rooms[.openLounge] = room
        try await setDisplayName(of: .sam, in: room)
        let readers = session.surface.readers
        let facts = RoomFacts(account: guest)
        try await scene.settle("the invite to Open Lounge in the guest's store") {
            (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                if case .known(.invited) = try facts.ownMembership(of: room, in: snapshot) { true } else { false }
            }.value) ?? false
        }
        try await session.actions.accept(room)
        let model = scene.worlds.org.model
        try await scene.settle("the guest's join of Open Lounge") { model.membership(of: guest, in: room) == "join" }
        try await at(CorpusTime.tuesday(hour: 10, minute: 5))
        let welcome = try await peerSends("Welcome! Guests can read and chat here.", from: .sam, in: room)
        manifest.expect(.room(room, named: "Open Lounge"), for: .guest)
        manifest.expect(.unencrypted(room), for: .guest)
        manifest.expect(.state(room, type: "m.room.guest_access", stateKey: ""), for: .guest)
        manifest.expect(.event(welcome, in: room), for: .guest)
        manifest.expect(.member(try user(.sam), named: CorpusPerson.sam.displayName, in: room), for: .guest)
        manifest.made(.guestSignIn)
        manifest.made(.guestRoom)
        try await at(CorpusTime.now)
        let manifest = manifest
        let scene = scene
        let session = session
        try await scene.settle("row 24 in the guest's store") {
            (try? await CorpusPresence.unmet(manifest, in: session, scene: scene).isEmpty) ?? false
        }
        return manifest
    }
}
