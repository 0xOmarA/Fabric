import AppKit
import FabricAppRole
import FabricCore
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

    /// The sidebar's badge of `room`; nil while the sidebar does not list it.
    static func badge(of room: RoomId, in app: CapabilityApp) -> RoomBadge? {
        (try? app.session)?.listModel.content.items.first { $0.id == room }?.badge
    }
}
