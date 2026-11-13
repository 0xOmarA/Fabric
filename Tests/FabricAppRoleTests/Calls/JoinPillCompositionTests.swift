import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// The header's Join pill and the rule a press of it reads (3.25.1): the header draws the call button from the rule as
/// it read at the last redraw, and `pressJoin` reads the rule again, so a pill the rule no longer reads must not stay,
/// and a press the rule refuses anyway must not be dropped without a word.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JoinPillCompositionTests {
    /// A call rings for the user in the shown conversation, so the header draws Join; then another conversation is
    /// shown. Until its facts are read the header keeps the conversation shown before, but its call button takes the rule
    /// as it reads now: no Join is left for a call that is not this conversation's, whose press would be dropped.
    @Test func showingAnotherConversationTakesTheRingingJoinAwayAtOnce() async throws {
        // Arrange
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let window = open.window
        let calls = open.session.calls
        let ringing = open.rooms[0]
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "join-pill"), in: ringing, age: .unknown(.notReportedByServer), sinceReceipt: .zero,
            joinRule: .notPublic)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) }
        let readsBefore = window.statistics.conversationReads

        // Act
        open.session.open(open.rooms[1], origin: .keyboard)
        let drawn = window.header.content?.call
        let rule = window.menuRules.callItem
        let readsThen = window.statistics.conversationReads
        await open.scene.settle { window.statistics.conversationReads > readsThen }
        await calls.registry.hangUp(in: ringing)
        await open.close()

        // Assert
        #expect(readsThen == readsBefore)
        #expect(rule == .hidden)
        #expect(drawn == rule)
    }

    /// A press of Join the rule refuses: the account went offline while a call rang and the header was not redrawn
    /// for it (every redraw path of the connection held back, as any input that changes without a redraw would leave it). The press
    /// itself redraws the pill as the rule reads now, disabled, before anything else runs, and says why with the offline
    /// line the app shows elsewhere.
    @Test func aRefusedJoinRedrawsThePillAndSaysWhy() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: events)
        let window = open.window
        let calls = open.session.calls
        let ringing = open.rooms[0]
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "join-refused"), in: ringing, age: .unknown(.notReportedByServer), sinceReceipt: .zero,
            joinRule: .notPublic)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) }
        // Every path that redraws the header for the connection held back: the connectivity callback, and the call
        // surfaces' and calls' changes, which also follow the connection.
        open.session.health.connectivityChanged = {}
        calls.surfacesChanged = {}
        calls.changed = {}
        events.goOffline()
        await open.scene.settle { open.session.health.isOffline }
        let stale = window.header.content?.call
        let informedBefore = open.scene.prompts.informations

        // Act
        window.header.callButton.performClick(nil)
        let redrawn = window.header.content?.call
        await open.scene.settle { open.scene.prompts.informations.count > informedBefore.count }
        let informed = Array(open.scene.prompts.informations.dropFirst(informedBefore.count))
        await calls.registry.hangUp(in: ringing)
        await open.close()

        // Assert
        #expect(stale == .join(JoinItem(purpose: .answer, enablement: .enabled)))
        #expect(redrawn == .join(JoinItem(purpose: .answer, enablement: .disabled)))
        #expect(informed == ["You are offline. Fabric reconnects by itself."])
    }
}
