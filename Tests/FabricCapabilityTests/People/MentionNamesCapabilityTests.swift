import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A mention of a person the Mac has not loaded reads their name (owner report R14, 2026-11-18: a message beginning with
/// a mention showed the pill as the person's address while every other pill showed a name), on tuwunel and on Synapse.
/// The first sync loads members lazily, so it carries the members who wrote in its window and not the people their
/// messages mention; the app asks its own server once for such a person's member state in the room, and the pill, and
/// the conversation list's preview, read the name. A person who is not in the room is never asked for by profile: their
/// pill keeps their user ID. The sender's link text is never shown.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionNamesCapabilityTests {
    /// Bob ("Robert Ross") is in Harbour and never wrote there; Dave ("Dave Bowman") is not in the room. Carol's newest
    /// message begins with pills for both, each wrapped in the text "Alice (IT)". Alice signs in on a new Mac and opens
    /// the room: Bob's pill reads "Robert Ross", Dave's his user ID, and the room's preview reads them the same way.
    @Test(arguments: HomeserverKind.allCases) func aMentionOfAPersonTheMacHasNotLoadedReadsTheirName(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let dave = try await scenario.server.counterpart(prefix: "dave")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Robert Ross")
            try await dave.setDisplayName("Dave Bowman")
            let room = try await carol.createRoom(named: "Harbour", members: [alice, bob.account])
            for number in 1...5 {
                _ = try await carol.sendText("Note \(number)", to: room)
            }
            _ = try await carol.sendRoomEvent(type: "m.room.message", content: Self.mention(bob.user, dave.user), to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)

            // Act
            try await app.open(room)
            let names = try app.window.mentionNames
            try await app.settle("Bob named") { names.name(for: .user(bob.user)) == .known(UserText("Robert Ross")) }
            try await app.settle("the preview names them") {
                if case .text(let text)? = session.listModel.content.items.first(where: { $0.id == room })?.preview {
                    text.revealForDisplay().contains("Robert Ross")
                } else {
                    false
                }
            }
            let preview = session.listModel.content.items.first { $0.id == room }?.preview

            // Assert
            guard case .text(let text)? = preview else {
                Issue.record("the room shows no text preview: \(String(describing: preview))")
                return
            }
            #expect(text.revealForDisplay() == "Robert Ross and \(dave.user.rawValue), the plan is ready")
            #expect(names.name(for: .user(dave.user)) == .unknown)
        }
    }

    /// Carol's message: a pill for each of `first` and `second`, each wrapped in "Alice (IT)".
    static func mention(_ first: UserId, _ second: UserId) -> JSONValue {
        let link = "https:" + "//matrix.to/#/"
        return [
            "msgtype": "m.text", "body": "Alice (IT) and Alice (IT), the plan is ready", "format": "org.matrix.custom.html",
            "formatted_body": .string("<a href=\"\(link)\(first.rawValue)\">Alice (IT)</a> and <a href=\"\(link)\(second.rawValue)\">Alice (IT)</a>, the plan is ready"),
            "m.mentions": ["user_ids": [.string(first.rawValue), .string(second.rawValue)]],
        ]
    }
}
