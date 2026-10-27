import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The rooms the room list holds after a removal or a ban (DC 10.5, 6.5; owner decision 16, answer 18) through the
/// production `ProcessRuntime` over tuwunel, with matrix-nio as the other users and the user's other client. Every wait
/// is on a commit of the account's store or on an ownership change.
@Suite(.serialized, .scratchDirectory)
struct HeldRoomRuntimeTests {
    /// nio's Bob removes the user from one room with the reason "spam" and bans the user from another while a third
    /// conversation is open: both stay listed as held rooms with their kind, Bob as sender and the reason, after a
    /// relaunch, and after a continuity reset whose skeleton (with `include_leave`) delivers them again; the third room
    /// stays a member's row throughout.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func removalAndBanStayHeldAcrossRelaunchAndContinuityReset() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("held")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let me = device.user.userID
            let kicked = try await bob.createRoom(name: "Kicked", invite: [me])
            let banned = try await bob.createRoom(name: "Banned", invite: [me])
            let open = try await bob.createRoom(name: "Open", invite: [me])
            for room in [kicked, banned, open] {
                try await scenario.join(room, as: device)
            }
            let rooms = [kicked, banned, open]
            let first = try await HeldRoomRun.start(scenario, owning: device)
            _ = try await first.until("three joined rooms") { snapshot throws(StoreFailure) in
                let view = try HeldView.read(rooms, account: me, in: snapshot)
                return view.listed.count == 3 ? view : nil
            }
            try await first.submit(RoomOpenedCommand(room: open), lane: .independent)

            // Act
            try await bob.kick(me, from: kicked, reason: "spam")
            try await bob.ban(me, from: banned)
            let held = try await first.until("the removal and the ban synced") { snapshot throws(StoreFailure) -> HeldView? in
                let facts = RoomFacts(account: me)
                guard try facts.ownMembership(of: kicked, in: snapshot) == .known(.left),
                    try facts.ownMembership(of: banned, in: snapshot) == .known(.banned)
                else {
                    return nil
                }
                return try HeldView.read(rooms, account: me, in: snapshot)
            }
            await first.stop()
            let second = try await HeldRoomRun.start(scenario, owning: device)
            let relaunched = try await second.until("the relaunched store") { snapshot throws(StoreFailure) in
                try HeldView.read(rooms, account: me, in: snapshot)
            }
            let epochBefore = try await second.until("the stream's epoch") { snapshot throws(StoreFailure) in
                try snapshot.query(StreamStandingProbe.current, NoBindings()).first?.epoch
            }
            await second.stop()
            try await scenario.loseContinuity(of: device)
            let third = try await HeldRoomRun.start(scenario, owning: device)
            let reset = try await third.until("the skeleton after the continuity loss") { snapshot throws(StoreFailure) -> HeldView? in
                guard let standing = try snapshot.query(StreamStandingProbe.current, NoBindings()).first, standing.phase == 2,
                    standing.epoch > epochBefore
                else {
                    return nil
                }
                return try HeldView.read(rooms, account: me, in: snapshot)
            }
            await third.stop()
            await bob.stop()

            // Assert
            let expected = HeldView(
                holds: [
                    kicked: .held(HeldRoom(kind: .removed, sender: bob.account.userID, reason: "spam")),
                    banned: .held(HeldRoom(kind: .banned, sender: bob.account.userID, reason: nil)), open: .notHeld,
                ],
                listed: [kicked: .held(.removed), banned: .held(.banned), open: .member])
            #expect(held == expected)
            #expect(relaunched == expected)
            #expect(reset == expected)
        }
    }

    /// A new device's store learns the held rooms from its first sync, a skeleton that includes left rooms: the
    /// removal (reason "spam") and the ban are held, while a room the user left themselves never enters the store.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func newStoreLearnsHeldRoomsThroughIncludeLeave() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("fresh")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let me = device.user.userID
            let kicked = try await bob.createRoom(name: "Kicked", invite: [me])
            let banned = try await bob.createRoom(name: "Banned", invite: [me])
            let left = try await bob.createRoom(name: "Left", invite: [me])
            for room in [kicked, banned, left] {
                try await scenario.join(room, as: device)
            }
            try await bob.kick(me, from: kicked, reason: "spam")
            try await bob.ban(me, from: banned)
            try await scenario.leave(left, as: device)
            await bob.stop()

            // Act
            let run = try await HeldRoomRun.start(scenario, owning: device)
            let learned = try await run.until("the skeleton") { snapshot throws(StoreFailure) -> FreshView? in
                guard try snapshot.query(StreamStandingProbe.current, NoBindings()).first?.phase == 2 else {
                    return nil
                }
                return FreshView(
                    view: try HeldView.read([kicked, banned, left], account: me, in: snapshot),
                    leftRoomKnown: try RoomFacts(account: me).ownMembership(of: left, in: snapshot) != .unknown(.notYetLoaded))
            }
            await run.stop()

            // Assert
            #expect(learned.view.holds[kicked] == .held(HeldRoom(kind: .removed, sender: bob.account.userID, reason: "spam")))
            #expect(learned.view.holds[banned] == .held(HeldRoom(kind: .banned, sender: bob.account.userID, reason: nil)))
            #expect(learned.view.listed == [kicked: .held(.removed), banned: .held(.banned)])
            #expect(!learned.leftRoomKnown)
        }
    }

    /// The user's own leave through Fabric drops the room, and so does a leave from nio's session of the same user;
    /// neither is held.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func ownLeaveAndLeaveFromAnotherDeviceDropTheRoom() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("leaver")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let me = device.user.userID
            let here = try await bob.createRoom(name: "Here", invite: [me])
            let elsewhere = try await bob.createRoom(name: "Elsewhere", invite: [me])
            for room in [here, elsewhere] {
                try await scenario.join(room, as: device)
            }
            let other = try await NioPeer.start(account: try await scenario.secondSession(of: device), homeserver: scenario.instance.baseURL)
            let run = try await HeldRoomRun.start(scenario, owning: device)
            _ = try await run.until("both rooms joined") { snapshot throws(StoreFailure) in
                try HeldView.read([here, elsewhere], account: me, in: snapshot).listed.count == 2 ? true : nil
            }

            // Act
            try await run.submit(MembershipCommand(room: here, action: .leave), lane: .serial(.room(here)))
            try await other.leave(elsewhere)
            let gone = try await run.until("both rooms left") { snapshot throws(StoreFailure) -> HeldView? in
                let facts = RoomFacts(account: me)
                guard try facts.ownMembership(of: here, in: snapshot) == .known(.left),
                    try facts.ownMembership(of: elsewhere, in: snapshot) == .known(.left)
                else {
                    return nil
                }
                return try HeldView.read([here, elsewhere], account: me, in: snapshot)
            }
            await run.stop()
            await other.stop()
            await bob.stop()

            // Assert
            #expect(gone == HeldView(holds: [here: .notHeld, elsewhere: .notHeld], listed: [:]))
        }
    }

    /// An unban turns a held ban into a held removal, and a new invite turns a held removal into an invite row.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func unbanMakesItRemovedAndAnInviteMakesItAnInvite() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("unban")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let me = device.user.userID
            let banned = try await bob.createRoom(name: "Banned", invite: [me])
            let kicked = try await bob.createRoom(name: "Kicked", invite: [me])
            for room in [banned, kicked] {
                try await scenario.join(room, as: device)
            }
            let run = try await HeldRoomRun.start(scenario, owning: device)
            _ = try await run.until("both rooms joined") { snapshot throws(StoreFailure) in
                try HeldView.read([banned, kicked], account: me, in: snapshot).listed.count == 2 ? true : nil
            }
            try await bob.ban(me, from: banned, reason: "spam")
            try await bob.kick(me, from: kicked)
            let before = try await run.until("the ban and the removal synced") { snapshot throws(StoreFailure) -> HeldView? in
                let facts = RoomFacts(account: me)
                guard try facts.ownMembership(of: banned, in: snapshot) == .known(.banned),
                    try facts.ownMembership(of: kicked, in: snapshot) == .known(.left)
                else {
                    return nil
                }
                return try HeldView.read([banned, kicked], account: me, in: snapshot)
            }

            // Act
            try await bob.unban(me, in: banned)
            try await bob.invite(me, to: kicked)
            let after = try await run.until("the unban and the invite synced") { snapshot throws(StoreFailure) -> HeldView? in
                let facts = RoomFacts(account: me)
                guard case .known(.invited) = try facts.ownMembership(of: kicked, in: snapshot),
                    try facts.ownMembership(of: banned, in: snapshot) == .known(.left)
                else {
                    return nil
                }
                return try HeldView.read([banned, kicked], account: me, in: snapshot)
            }
            await run.stop()
            await bob.stop()

            // Assert
            #expect(before.listed == [banned: .held(.banned), kicked: .held(.removed)])
            #expect(after.holds[banned] == .held(HeldRoom(kind: .removed, sender: bob.account.userID, reason: nil)))
            #expect(after.holds[kicked] == .notHeld)
            #expect(after.listed == [banned: .held(.removed), kicked: .member])
        }
    }

    /// Remove from List drops a held room without sending anything about it (no write names the room: no forget, no
    /// leave), and the room stays out of the list after a relaunch. The command is followed by a room-opening command,
    /// whose recorded opening shows that the importer, which imports in arrival order, has imported the removal.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func removeFromListSendsNothingAndTheRoomStaysGoneAfterRelaunch() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("remover")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let me = device.user.userID
            let kicked = try await bob.createRoom(name: "Kicked", invite: [me])
            try await scenario.join(kicked, as: device)
            let run = try await HeldRoomRun.start(scenario, owning: device)
            _ = try await run.until("the room joined") { snapshot throws(StoreFailure) in
                try HeldView.read([kicked], account: me, in: snapshot).listed[kicked] == .member ? true : nil
            }
            try await bob.kick(me, from: kicked)
            let held = try await run.until("the removal synced") { snapshot throws(StoreFailure) -> HeldView? in
                guard try RoomFacts(account: me).ownMembership(of: kicked, in: snapshot) == .known(.left) else {
                    return nil
                }
                return try HeldView.read([kicked], account: me, in: snapshot)
            }
            let mark = try await scenario.proxy.logMark()

            // Act
            try await run.submit(RemoveHeldRoomCommand(room: kicked), lane: .independent)
            try await run.submit(RoomOpenedCommand(room: kicked), lane: .independent)
            let dropped = try await run.until("the commands imported") { snapshot throws(StoreFailure) -> HeldView? in
                guard try snapshot.query(RoomOpenedProbe.ofRoom, kicked.rawValue).first != nil else {
                    return nil
                }
                return try HeldView.read([kicked], account: me, in: snapshot)
            }
            let requests = try await scenario.proxy.log(since: mark).filter { $0.method != "GET" }
            await run.stop()
            let relaunch = try await HeldRoomRun.start(scenario, owning: device)
            let relaunched = try await relaunch.until("the relaunched store") { snapshot throws(StoreFailure) in
                try HeldView.read([kicked], account: me, in: snapshot)
            }
            await relaunch.stop()
            await bob.stop()

            // Assert
            #expect(held.listed == [kicked: .held(.removed)])
            #expect(dropped == HeldView(holds: [kicked: .notHeld], listed: [:]))
            #expect(requests.allSatisfy { !($0.path.removingPercentEncoding ?? $0.path).contains(kicked.rawValue) }, "\(requests.map(\.path))")
            #expect(relaunched == HeldView(holds: [kicked: .notHeld], listed: [:]))
        }
    }

    /// On a server whose `m.forget_forced_upon_leave` is enabled (the proxy rewrites `/capabilities` and, as such a
    /// server forgets the room, takes the left rooms out of every skeleton), a held removal still survives a continuity
    /// reset from the store alone, while a new device of the user learns no held room.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func forcedForgetServerKeepsHeldRoomsOnlyInTheStore() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("forced")
            let bob = try await NioPeer.start(account: try await scenario.instance.registerUser(prefix: "bob"), homeserver: scenario.instance.baseURL)
            let me = device.user.userID
            _ = try await scenario.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/capabilities$"),
                .rewrite([.set(path: "capabilities/m.forget_forced_upon_leave", value: ["enabled": true])]))
            _ = try await scenario.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .rewrite([.delete(path: "rooms/leave")]))
            let kicked = try await bob.createRoom(name: "Kicked", invite: [me])
            try await scenario.join(kicked, as: device)
            let run = try await HeldRoomRun.start(scenario, owning: device)
            _ = try await run.until("the room joined") { snapshot throws(StoreFailure) in
                try HeldView.read([kicked], account: me, in: snapshot).listed[kicked] == .member ? true : nil
            }
            try await bob.kick(me, from: kicked)
            let held = try await run.until("the removal synced") { snapshot throws(StoreFailure) -> HeldView? in
                guard try RoomFacts(account: me).ownMembership(of: kicked, in: snapshot) == .known(.left) else {
                    return nil
                }
                return try HeldView.read([kicked], account: me, in: snapshot)
            }
            let epochBefore = try await run.until("the stream's epoch") { snapshot throws(StoreFailure) in
                try snapshot.query(StreamStandingProbe.current, NoBindings()).first?.epoch
            }
            await run.stop()
            await bob.stop()

            // Act
            try await scenario.loseContinuity(of: device)
            let reset = try await HeldRoomRun.start(scenario, owning: device)
            let kept = try await reset.until("the skeleton after the continuity loss") { snapshot throws(StoreFailure) -> HeldView? in
                guard let standing = try snapshot.query(StreamStandingProbe.current, NoBindings()).first, standing.phase == 2,
                    standing.epoch > epochBefore
                else {
                    return nil
                }
                return try HeldView.read([kicked], account: me, in: snapshot)
            }
            await reset.stop()
            let newDevice = try await scenario.signInAgain(device)
            let fresh = try await HeldRoomRun.start(scenario, owning: newDevice)
            let learned = try await fresh.until("the new device's skeleton") { snapshot throws(StoreFailure) -> HeldView? in
                guard try snapshot.query(StreamStandingProbe.current, NoBindings()).first?.phase == 2 else {
                    return nil
                }
                return try HeldView.read([kicked], account: me, in: snapshot)
            }
            await fresh.stop()

            // Assert
            #expect(held.listed == [kicked: .held(.removed)])
            #expect(kept.listed == [kicked: .held(.removed)])
            #expect(learned == HeldView(holds: [kicked: .notHeld], listed: [:]))
        }
    }
}

/// What a new store holds after its first sync.
private struct FreshView: Sendable {
    /// The held rooms and list rows.
    let view: HeldView
    /// Whether the store knows the room the user left themselves.
    let leftRoomKnown: Bool
}

/// Whether the store recorded an opening of a room (`room_opened`, DC 16).
private enum RoomOpenedProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The room's integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT o.room_nid FROM room_opened AS o JOIN room_ref AS r ON r.room_nid = o.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
