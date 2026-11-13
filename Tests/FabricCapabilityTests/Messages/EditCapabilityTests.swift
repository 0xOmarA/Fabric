import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Edit through the app as it ships (PLAN W15.2; trace row CAP-edit): Alice edits her message in place from its row,
/// and Bob's nio client and tuwunel hold the replacement; the reverse, Bob's edit from nio, replaces the text Alice's
/// row shows. The pattern is `SendReceiveCapabilityTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EditCapabilityTests {
    /// Alice takes Edit on her own message's row, changes the text and saves: tuwunel holds her `m.replace` of that
    /// message with the new text in `m.new_content`, nio delivers the same event to Bob, and her row shows the new text
    /// marked edited.
    @Test(arguments: HomeserverKind.allCases) func editInPlaceReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Lunch at noon?")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "Lunch at noon?" }) == true
            }
            let original = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event

            // Act
            try await app.perform(.edit, on: original)
            try await app.settle("the edit field in the message's row") { (try? app.window.pane.inlineEditor) != nil }
            try await app.saveEdit("Lunch at one?")
            try await app.settle("the edited text in Alice's row") {
                guard case .message(let message) = try? app.shownItem(original)?.content else {
                    return false
                }
                return message.header.edit == .edited && VisibleText.of(message.document) == "Lunch at one?"
            }

            // Assert
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: room).messages(from: alice.userID)
            let edits = atTuwunel.filter { $0.relation?.type == "m.replace" }
            #expect(atTuwunel.map(\.event).first == original)
            #expect(edits.map(\.relation) == [CapabilityRelation(type: "m.replace", event: original)])
            #expect(edits.map(\.newBody) == ["Lunch at one?"])
            #expect(atNio.map(\.event) == atTuwunel.map(\.event))
            #expect(atNio.last?.newBody == "Lunch at one?")
            #expect(try app.shownMessages().filter { $0.sender == alice.userID } == [ShownMessage(event: original, sender: alice.userID, text: "Lunch at one?")])
        }
    }

    /// Bob edits his message from nio: Alice's open room shows the new text in the original's row, marked edited, and no
    /// row of its own for the edit.
    @Test(arguments: HomeserverKind.allCases) func editFromNioReplacesTheTextInTheOpenTimeline(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let original = try await bob.sendText("See you at noon", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(original)) != nil }

            // Act
            _ = try await bob.edit(original, to: "See you at one", in: room)
            try await app.settle("Bob's edit in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == original && $0.text == "See you at one" }) == true
            }

            // Assert
            guard case .message(let message) = try app.shownItem(original)?.content else {
                Issue.record("Bob's message shows as \(String(describing: try app.shownItem(original)?.content))")
                return
            }
            #expect(message.header.edit == .edited)
            #expect(try app.shownMessages().filter { $0.sender == bob.user } == [ShownMessage(event: original, sender: bob.user, text: "See you at one")])
        }
    }
}
