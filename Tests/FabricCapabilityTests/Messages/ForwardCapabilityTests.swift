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

/// Forwarding through the app as it ships (PLAN W15.2; trace row CAP-forward): Alice forwards Bob's message from one
/// conversation to another, and tuwunel and Bob's nio client hold her copy in the conversation she chose. The pattern is
/// `SendReceiveCapabilityTests`'. A message another client forwards is an ordinary message to Fabric (Matrix has no
/// forwarding relation), which `SendReceiveCapabilityTests` receives. The second test forwards a reply out of an encrypted
/// conversation, whose relation only its cleartext envelope carries; the third forwards into an encrypted one; the fourth
/// shows Forward… absent while no conversation would take the copy (DESIGN.md 3.8.5, D20).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ForwardCapabilityTests {
    /// Bob's message in Plans was edited; Alice points at its row and clicks the hover bar's Forward (D20), and picks
    /// Design Review in the chooser, which offers both conversations: tuwunel holds in Design Review her `m.room.message`
    /// with the edited text and no `m.relates_to`, nio delivers it to Bob, Plans gets nothing from her, her copy shows in
    /// Design Review, and the "Forwarded to Design Review" toast confirms it (C70), announced, with no sheet.
    @Test func forwardFromTheHoverBarReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", members: [alice])
            let review = try await bob.createRoom(named: "Design Review", members: [alice])
            let message = try await bob.sendText("Agenda: budget", to: plans)
            _ = try await bob.edit(message, to: "Agenda: budget, venue", in: plans)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(plans)
            let window = try app.window
            try await app.settle("Bob's edited message in Alice's timeline, Forward… read as reachable") {
                (try? app.shownMessages().contains { $0.event == message && $0.text == "Agenda: budget, venue" }) == true
                    && window.timeline.model?.forwarding.current == .reachable
            }
            app.prompts.conversation = review
            let cells = try await app.hoverCells(on: message)

            // Act
            try await app.pressHoverCell(TimelineRowAction.forward.title, on: message)
            try await app.settle("the forward's toast") { window.toasts.showing != nil }
            let toast = window.toasts.showing?.toast
            try await app.open(review)
            try await app.settle("Alice's copy placed in Design Review") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "Agenda: budget, venue" }) == true
            }

            // Assert
            let copy = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.messageEvents(of: review, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: review).messages(from: alice.userID)
            #expect(cells.names.dropLast().last == TimelineRowAction.forward.title)
            #expect(!cells.disabled.contains(TimelineRowAction.forward.title))
            #expect(app.prompts.conversationChoices.map { $0.map(\.room) } == [[review, plans]])
            #expect(toast == .forwarded(destination: "Design Review"))
            #expect(app.announcements.spoken.contains(Toast.forwarded(destination: "Design Review").text))
            #expect(app.prompts.informations.isEmpty)
            #expect(atTuwunel.map(\.event) == [copy])
            #expect(atTuwunel.map(\.body) == ["Agenda: budget, venue"])
            #expect(atTuwunel.map(\.relation) == [nil])
            #expect(atNio.map(\.event) == [copy])
            #expect(atNio.map(\.body) == ["Agenda: budget, venue"])
            #expect(try await scenario.server.messageEvents(of: plans, as: bob.account).messages(from: alice.userID).isEmpty)
        }
    }

    /// In the encrypted Plans, Bob answers his own question with a reply that carries the legacy fallback (his question
    /// and his user ID quoted in both bodies), which Alice's row shows as "I will" with its quote card; she forwards it to
    /// Design Review, which is not encrypted. The relation of an encrypted reply is in its cleartext envelope only, so the
    /// copy must still lose the fallback: tuwunel and nio hold in Design Review "I will" in both bodies with no
    /// `m.relates_to`, and none of Bob's encrypted question reaches the clear conversation.
    @Test func forwardOfAnEncryptedReplyLeavesItsFallbackBehind() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let review = try await bob.createRoom(named: "Design Review", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let server = scenario.server
            try await app.settle("Alice's new device's keys at tuwunel", untilAsync: {
                (try? await server.devicesWithKeys(of: alice.userID, as: bob.account))?.isEmpty == false
            })
            try await bob.nio.syncOnce()
            let question = try await bob.sendText("Who brings the projector?", to: plans)
            let answer = try await bob.reply(to: question, of: bob.user, quoting: "Who brings the projector?", with: "I will", in: plans)
            try await app.open(plans)
            try await app.settle("Bob's decrypted reply in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == answer && $0.text == "I will" }) == true
                    && ReplyCapabilityTests.quoted(by: answer, in: app) == question
            }
            app.prompts.conversation = review

            // Act
            try await app.perform(.forward, on: answer)
            try await app.open(review)
            try await app.settle("Alice's copy placed in Design Review") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let copy = try #require(try app.shownMessages().first { $0.sender == alice.userID })
            let atTuwunel = try await scenario.server.messageEvents(of: review, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: review).messages(from: alice.userID)
            #expect(copy.text == "I will")
            #expect(atTuwunel.map(\.event) == [copy.event])
            #expect(atTuwunel.map(\.body) == ["I will"])
            #expect(atTuwunel.map(\.formattedBody) == ["I will"])
            #expect(atTuwunel.map(\.relation) == [nil])
            #expect(atNio.map(\.event) == [copy.event])
            #expect(atNio.map(\.body) == ["I will"])
            #expect(atNio.map(\.formattedBody) == ["I will"])
        }
    }

    /// Alice forwards Bob's reply from the clear Plans into the encrypted Vault (EI 1.17): tuwunel holds in Vault her
    /// `m.room.encrypted` with no cleartext body and no `m.relates_to`, and Bob's nio decrypts it to "I will", an
    /// `m.room.message` without `m.relates_to`; the reply's relation stays in Plans. Bob cross-signed his nio device, so
    /// Alice's default sharing policy (`crossSignedOnly`) gives it the room key.
    @Test func forwardIntoAnEncryptedConversationIsEncrypted() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", members: [alice])
            let vault = try await bob.createRoom(named: "Vault", encryption: .encrypted, members: [alice])
            let question = try await bob.sendText("Who brings the projector?", to: plans)
            let answer = try await bob.reply(to: question, with: "I will", in: plans)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(plans)
            try await app.settle("Bob's reply in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == answer && $0.text == "I will" }) == true
            }
            app.prompts.conversation = vault

            // Act
            try await app.perform(.forward, on: answer)
            try await app.open(vault)
            try await app.settle("Alice's copy placed in Vault") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "I will" }) == true
            }

            // Assert
            let copy = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.messageEvents(of: vault, as: bob.account).filter { $0.sender == alice.userID && $0.event == copy }
            try await bob.nio.syncOnce()
            let atNio = try await bob.messageEvents(in: vault).messages(from: alice.userID)
            #expect(atTuwunel.map(\.type) == ["m.room.encrypted"])
            #expect(atTuwunel.map(\.body) == [nil])
            #expect(atTuwunel.map(\.relation) == [nil])
            #expect(atNio.map(\.event) == [copy])
            #expect(atNio.map(\.body) == ["I will"])
            #expect(atNio.map(\.relation) == [nil])
        }
    }

    /// Alice is joined to Announcements only, where Bob raised `m.room.message` above her power: no conversation would
    /// take a copy, so the row offers no Forward… and its hover bar shows no Forward (DESIGN.md 3.8.5). Bob then adds her
    /// to Design Review, and both offer it at once; the chooser lists Design Review alone.
    @Test func forwardIsAbsentWhileNoConversationTakesTheCopy() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let announcements = try await bob.createRoom(named: "Announcements", members: [alice])
            try await scenario.server.setEventLevel(of: "m.room.message", to: 50, in: announcements, as: bob.account)
            let notice = try await bob.sendText("Office closed on Friday", to: announcements)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(announcements)
            let window = try app.window
            try await app.settle("Bob's notice in Alice's timeline, Forward… read as unreachable") {
                (try? app.shownMessages().contains { $0.event == notice }) == true && window.timeline.model?.forwarding.current == .unreachable
            }
            let withheld = (menu: app.offeredActions(on: notice), cells: try await app.hoverCells(on: notice).names)

            // Act
            let review = try await bob.createRoom(named: "Design Review", members: [alice])
            try await app.settle("Forward… offered once Design Review takes a copy") {
                app.offeredActions(on: notice).contains(TimelineRowAction.forward.title)
            }
            let offered = try await app.hoverCells(on: notice).names
            app.prompts.conversation = review
            try await app.perform(.forward, on: notice)
            try await app.settle("the chooser") { !app.prompts.conversationChoices.isEmpty }

            // Assert
            #expect(!withheld.menu.contains(TimelineRowAction.forward.title))
            #expect(withheld.menu.contains(TimelineRowAction.copy.title))
            #expect(!withheld.cells.contains(TimelineRowAction.forward.title))
            #expect(offered.contains(TimelineRowAction.forward.title))
            #expect(app.prompts.conversationChoices.map { $0.map(\.room) } == [[review]])
        }
    }
}
