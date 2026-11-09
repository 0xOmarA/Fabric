import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Storage cleanup through the app as it ships (PLAN W15.2; trace row CAP-storage-cleanup; DC 16 "Forgotten rooms"):
/// Alice's app composed from its composition root over its real store, and Bob a nio client of the same server. The
/// user's own cleanup is Forget Conversation… on a conversation she was removed from: the server forgets it for her, and
/// the store's compaction deletes its messages from this Mac while it keeps the room's state.
///
/// The effect is read where it is: tuwunel's sync of Alice's left rooms (a forgotten room is no longer listed), the room
/// list of her window, and her account's store on this Mac.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StorageCleanupCapabilityTests {
    /// Bob removes Alice from a conversation whose messages her app stored; she presses Forget Conversation… in its
    /// details and confirms: tuwunel no longer lists the room among her left rooms, her list no longer shows it, and her
    /// store keeps none of its messages but still its state.
    @Test func storageCleanupForgettingARemovedConversationDeletesItsMessagesFromThisMac() async throws {
        try await CapabilityScenario.run { scenario in try await Self.forgetRemovedConversation(in: scenario) }
    }

    /// The forget of `storageCleanupForgettingARemovedConversationDeletesItsMessagesFromThisMac()` in `scenario`.
    private static func forgetRemovedConversation(in scenario: CapabilityScenario) async throws {
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Old project", members: [alice])
            _ = try await bob.sendText("Kickoff notes", to: room)
            let last = try await bob.sendText("Final notes", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.openConversation(room)
            try await app.settle("Bob's messages in Alice's timeline") { (try? app.shownMessages().contains { $0.event == last }) == true }
            let stored = try await app.storedEvents(of: room)
            try await bob.remove(alice.userID, from: room)
            try await app.settle("the conversation held after the removal") { (try? app.listStanding(of: room)) == .held(.removed) }
            let leftBefore = try await scenario.server.leftRooms(of: alice)

            // Act
            try await app.pressDetailsRow("Forget Conversation…") { command in
                if case .forget = command { true } else { false }
            }
            let session = try app.session
            try await app.settle("the conversation gone from the list") { !session.listModel.content.items.contains { $0.id == room } }
            try await app.settle("its messages gone from this Mac", untilAsync: { (try? await app.storedEvents(of: room).messages) == 0 })

            // Assert
            let kept = try await app.storedEvents(of: room)
            let leftAfter = try await scenario.server.leftRooms(of: alice)
            let forgets = try await scenario.server.listener.finishedLog { $0.method == "POST" && $0.path.hasSuffix("/forget") }
            let asked = app.prompts.confirmations.count
            let storedMessages: Int64 = stored.messages
            let storedState: Int64 = stored.state
            let keptMessages: Int64 = kept.messages
            let keptState: Int64 = kept.state
            #expect(storedMessages == 2)
            #expect(leftBefore.contains(room.rawValue))
            #expect(asked == 1)
            #expect(forgets.map(\.status) == [200])
            #expect(!leftAfter.contains(room.rawValue))
            #expect(keptMessages == 0)
            #expect(keptState == storedState + 1)
    }
}
