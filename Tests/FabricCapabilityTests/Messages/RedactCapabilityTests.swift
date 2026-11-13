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

/// Redact through the app as it ships (PLAN W15.2; trace row CAP-redact): Alice unsends her message from its row, and
/// Bob's nio client and tuwunel hold the redaction; the reverse, Bob's redaction from nio, removes his message from
/// Alice's timeline. The pattern is `SendReceiveCapabilityTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RedactCapabilityTests {
    /// Alice takes the Delete action on her own message's row and confirms the question: tuwunel holds her
    /// `m.room.redaction` of it and serves the message redacted, with no body; nio delivers the redaction to Bob; her row
    /// shows the message removed.
    @Test(arguments: HomeserverKind.allCases) func redactOwnMessageReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Wrong room, sorry")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }
            let sent = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event

            // Act
            try await app.perform(.delete, on: sent)
            try await app.settle("the message removed in Alice's timeline") {
                guard case .redacted = try? app.shownItem(sent)?.content else {
                    return false
                }
                return true
            }

            // Assert
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let atNio = try await bob.messageEvents(in: room).filter { $0.sender == alice.userID }
            let redactions = atTuwunel.filter { $0.type == "m.room.redaction" }
            #expect(app.prompts.confirmations.count == 1)
            #expect(redactions.map(\.redacts) == [sent])
            #expect(atTuwunel.first { $0.event == sent }.map { [$0.redacted, $0.body == nil] } == [true, true])
            #expect(atNio.filter { $0.type == "m.room.redaction" }.map(\.redacts) == [sent])
            #expect(try app.shownMessages().filter { $0.sender == alice.userID }.isEmpty)
        }
    }

    /// Bob redacts his message from nio: Alice's open room shows it removed, its text gone.
    @Test(arguments: HomeserverKind.allCases) func redactFromNioRemovesTheMessageFromTheOpenTimeline(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let sent = try await bob.sendText("The door code is 4512", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(sent)) != nil }

            // Act
            _ = try await bob.redact(sent, in: room)
            try await app.settle("Bob's message removed in Alice's timeline") {
                guard case .redacted = try? app.shownItem(sent)?.content else {
                    return false
                }
                return true
            }

            // Assert
            guard case .redacted(let header) = try app.shownItem(sent)?.content else {
                Issue.record("Bob's message shows as \(String(describing: try app.shownItem(sent)?.content))")
                return
            }
            #expect(header.sender == bob.user)
            #expect(try app.shownMessages().filter { $0.sender == bob.user }.isEmpty)
        }
    }
}
