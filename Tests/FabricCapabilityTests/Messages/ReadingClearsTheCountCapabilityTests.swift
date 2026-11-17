import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Reading a conversation clears its count in the sidebar, whatever kind of event is the newest one read (the owner's
/// report R18: the count stayed after reading, seen where activity lines were the newest events). Through the app as it
/// ships, against tuwunel and Synapse: Bob writes in Plans while Alice reads another conversation, then Plans gets
/// activity lines (Carol is invited and joins, Bob changes his name, Carol leaves); Plans shows a count; Alice opens
/// Plans and reads it; the sidebar shows it read and the server holds Alice's receipt.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReadingClearsTheCountCapabilityTests {
    @Test(arguments: HomeserverKind.allCases)
    func readingAConversationWhoseNewestEventsAreActivityLinesClearsItsCount(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let lobby = try await bob.createRoom(named: "Lobby", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(lobby)
            try await app.attend()
            let message = try await bob.sendText("Offsite agenda", to: room)
            try await bob.invite(carol.user, to: room)
            _ = try await carol.join(room.rawValue)
            try await bob.setDisplayName("Bob Ortiz")
            try await carol.leave(room)
            try await app.settle("Plans counted unread with its activity lines arrived") {
                Self.badge(of: room, in: app).map { $0 != .none && $0 != .notCounted } == true
            }
            let before = Self.badge(of: room, in: app)

            // Act
            try await app.open(room)
            try await app.attend()
            try await app.settle("Bob's message shown in Plans") { (try? app.shownItem(message)) != nil }
            try await app.settle("Plans read in the sidebar") { Self.badge(of: room, in: app) == RoomBadge.none }
            try await app.settle("Alice's receipt in Plans at the server", untilAsync: {
                (try? await scenario.server.served(room, as: bob.account).receipts.contains { $0.user == alice.userID && $0.thread == nil }) == true
            })

            // Assert
            #expect(before.map { $0 != .none } == true, "\(String(describing: before))")
            #expect(Self.badge(of: room, in: app) == RoomBadge.none)
        }
    }

    /// A reply in a thread among the activity lines: the main timeline shows the thread's root with its replies count,
    /// never the reply. Bob writes, Carol is invited and joins, answers in the thread of Bob's message and leaves; Alice
    /// opens Plans and reads it to its newest line; the sidebar shows it read.
    @Test(arguments: HomeserverKind.allCases)
    func aThreadReplyAmongTheActivityLinesDoesNotKeepTheCountOfTheMainTimeline(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let lobby = try await bob.createRoom(named: "Lobby", members: [alice])
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(lobby)
            try await app.attend()
            let message = try await bob.sendText("Offsite agenda", to: room)
            try await bob.invite(carol.user, to: room)
            _ = try await carol.join(room.rawValue)
            _ = try await carol.replyInThread(of: message, latest: message, with: "Count me in", in: room)
            try await carol.leave(room)
            try await app.settle("Plans counted unread") { Self.badge(of: room, in: app).map { $0 != .none && $0 != .notCounted } == true }
            let before = Self.badge(of: room, in: app)

            // Act
            try await app.open(room)
            try await app.attend()
            try await app.settle("Bob's message shown in Plans") { (try? app.shownItem(message)) != nil }
            try await app.settle("Plans read in the sidebar") { Self.badge(of: room, in: app) == RoomBadge.none }

            // Assert
            #expect(before.map { $0 != .none } == true, "\(String(describing: before))")
            #expect(Self.badge(of: room, in: app) == RoomBadge.none)
        }
    }

    /// A reaction this Mac cannot decrypt is left out of the timeline, as its cleartext relation says it is a reaction,
    /// so it must not keep the conversation unread either (R18's cause: the count took it for a message by its
    /// `m.room.encrypted` envelope, and no shown row could ever be read past it). In an encrypted conversation Bob writes,
    /// then reacts with a session Alice's Mac never received; Plans shows a count; Alice opens and reads it; the sidebar
    /// shows it read, and no row shows the reaction.
    @Test(arguments: HomeserverKind.allCases)
    func aReactionThisMacCannotDecryptDoesNotKeepTheCount(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let lobby = try await bob.createRoom(named: "Lobby", members: [alice])
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(lobby)
            try await app.attend()
            let message = try await bob.sendText("Offsite agenda", to: room)
            let reaction = try await scenario.server.sendEvent(
                type: "m.room.encrypted",
                content: [
                    "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEnACc2Vzc2lvbiB1bmtub3du", "session_id": "no-such-session-for-alice",
                    "sender_key": "nTQ2mY4p0Pz2xgD5Yb3yHqG0b3Kk2w1yH1vYf3z9xQ0", "device_id": "BOBPHONE",
                    "m.relates_to": ["rel_type": "m.annotation", "event_id": .string(message.rawValue), "key": "👍"],
                ], to: room, as: bob.account)
            try await app.settle("Plans counted unread") { Self.badge(of: room, in: app).map { $0 != .none && $0 != .notCounted } == true }
            let before = Self.badge(of: room, in: app)

            // Act
            try await app.open(room)
            try await app.attend()
            try await app.settle("Bob's message shown in Plans") { (try? app.shownItem(message)) != nil }
            try await app.settle("Plans read in the sidebar") { Self.badge(of: room, in: app) == RoomBadge.none }
            let reactionRow = try? app.shownItem(reaction)

            // Assert
            #expect(before.map { $0 != .none } == true, "\(String(describing: before))")
            #expect(Self.badge(of: room, in: app) == RoomBadge.none)
            #expect(reactionRow == nil, "the reaction this Mac cannot decrypt is shown: \(String(describing: reactionRow))")
        }
    }

    /// The sidebar's badge of `room`; nil while the sidebar does not list it.
    static func badge(of room: RoomId, in app: CapabilityApp) -> RoomBadge? {
        (try? app.session)?.listModel.content.items.first { $0.id == room }?.badge
    }
}
