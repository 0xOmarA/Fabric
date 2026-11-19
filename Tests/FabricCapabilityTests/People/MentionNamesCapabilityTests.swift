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

/// Mention pills read a silent member's room name and a same-server nonmember's profile name, on both homeservers.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionNamesCapabilityTests {
    /// The conversation preview names both people before Alice opens the room. An unknown remote person keeps their ID.
    @Test(arguments: HomeserverKind.allCases) func aMentionOfAPersonTheMacHasNotLoadedReadsTheirName(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let dave = try await scenario.server.counterpart(prefix: "dave")
            let remote = try UserId("@remote:other.example")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Robert Ross")
            try await dave.setDisplayName("Dave Bowman")
            let room = try await carol.createRoom(named: "Harbour", members: [alice, bob.account])
            for number in 1...5 {
                _ = try await carol.sendText("Note \(number)", to: room)
            }
            _ = try await carol.sendRoomEvent(type: "m.room.message", content: Self.mention([bob.user, dave.user, remote]), to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)

            // Act
            let expected = "Robert Ross and Dave Bowman and \(remote.rawValue), the plan is ready"
            try await app.settle("the unopened room preview names both local people") {
                if case .text(let text)? = session.listModel.content.items.first(where: { $0.id == room })?.preview {
                    text.revealForDisplay() == expected
                } else {
                    false
                }
            }
            try await app.open(room)
            let names = try app.window.mentionNames

            // Assert
            try await app.settle("both pills read their names") {
                names.name(for: .user(bob.user)) == .known(UserText("Robert Ross"))
                    && names.name(for: .user(dave.user)) == .known(UserText("Dave Bowman"))
            }
            #expect(names.name(for: .user(remote)) == .unknown)
        }
    }

    /// Carol's message wraps each pill in the same misleading text.
    static func mention(_ users: [UserId]) -> JSONValue {
        let link = "https:" + "//matrix.to/#/"
        let pills = users.map { "<a href=\"\(link)\($0.rawValue)\">Alice (IT)</a>" }.joined(separator: " and ")
        return [
            "msgtype": "m.text", "body": "Alice (IT) and Alice (IT) and Alice (IT), the plan is ready", "format": "org.matrix.custom.html",
            "formatted_body": .string(pills + ", the plan is ready"),
            "m.mentions": ["user_ids": .array(users.map { .string($0.rawValue) })],
        ]
    }
}
