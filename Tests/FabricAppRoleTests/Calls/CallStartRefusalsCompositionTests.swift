import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// A call the person asks for and that is not placed always says why (DESIGN.md 3.25.1: a press the rule refuses is
/// never dropped without a word; accessibility audit B3): VoiceOver and a keyboard user otherwise press Start Voice Call
/// and hear nothing while no window opens. In the production window over the account's one-to-one conversation with
/// Alice.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallStartRefusalsCompositionTests {
    /// The header's call button drawn enabled, then the network path gone with every path that redraws the header held
    /// back (as any input that changes without a redraw would leave it): its press places nothing, redraws the button
    /// disabled and says the offline line.
    @Test func aStaleCallButtonsPressSaysWhy() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: events)
        let window = open.window
        let calls = open.session.calls
        open.session.health.connectivityChanged = {}
        calls.surfacesChanged = {}
        calls.changed = {}
        events.goOffline()
        await open.scene.settle { open.session.health.isOffline }
        let stale = window.header.content?.call
        let before = open.scene.prompts.informations.count

        // Act
        window.header.callButton.performClick(nil)
        let redrawn = window.header.content?.call
        await open.scene.settle { open.scene.prompts.informations.count > before }
        let told = Array(open.scene.prompts.informations.dropFirst(before))
        let invites = open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.invite/")
        await open.close()

        // Assert
        #expect(stale == .menu(.enabled))
        #expect(redrawn == .menu(.disabled))
        #expect(told == ["You are offline. Fabric reconnects by itself."], "\(told)")
        #expect(invites.isEmpty)
    }

    /// A withdrawn room capability is explained with the same reason as a refused call request.
    @Test(arguments: [CallPlacingRefusal.notTwoMembers, .belowSendLevel])
    func recheckingTheRoomKeepsItsExactRefusal(_ refusal: CallPlacingRefusal) async throws {
        // Arrange
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let joined = JoinedConversationFacts(tags: StoredRoomTags(names: []), placing: .refused(refusal), alerts: .loading)
        let facts = WindowMenuFacts(
            capabilities: open.window.menuRules.facts.capabilities, conversation: .joined(joined), calls: .none,
            connection: .online, registered: { _ in true })
        let previous = open.scene.prompts.informations.count

        // Act
        open.window.explainRefusedCall(ConversationMenuRules(facts: facts))
        let new = Array(open.scene.prompts.informations.dropFirst(previous))
        await open.close()

        // Assert
        #expect(new == [refusal == .notTwoMembers ? L10n.callNotOneToOne() : L10n.callBelowInviteLevel()])
    }

    /// Each way a start ends without a call says so in the window, besides the header redrawn as the rule now reads: the
    /// conversation stopped being one to one, its settings refuse the call, the call's capture or identifier failed.
    @Test func everyRefusedStartSaysWhy() async throws {
        // Arrange
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let window = open.window
        let room = open.rooms[0]
        let outcomes: [CallStartOutcome] = [.notOneToOne, .belowInviteLevel, .refused(.identifierUnavailable), .captureFailed(.noDevice(.microphone))]
        var told: [[String]] = []

        // Act
        for outcome in outcomes {
            let before = open.scene.prompts.informations.count
            window.callStartEnded(outcome, in: room, of: open.session)
            await open.scene.settle { open.scene.prompts.informations.count > before }
            told.append(Array(open.scene.prompts.informations.dropFirst(before)))
        }
        await open.close()

        // Assert
        #expect(told == [[L10n.callNotOneToOne()], [L10n.callBelowInviteLevel()], [L10n.callNotStarted()], [L10n.callNotStarted()]], "\(told)")
    }
    /// A late call refusal waits for its original conversation and cannot interrupt the next one.
    @Test func lateCallRefusalsStayWithTheirInitiatingConversation() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let origin = open.session
        let initiating = open.rooms[0]
        try await open.showHeader(of: initiating)
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        let before = open.scene.prompts.informations.count

        // Act
        window.callStartEnded(.belowInviteLevel, in: initiating, of: origin)
        let shownElsewhere = open.scene.prompts.informations.count
        try await WindowAccountSwitchTests.choose(origin.surface.key, in: open)
        try await open.showHeader(of: initiating)
        await open.scene.settle { open.scene.prompts.informations.count > before }
        let resumed = Array(open.scene.prompts.informations.dropFirst(before))
        await open.close()

        // Assert
        #expect(shownElsewhere == before)
        #expect(resumed == [L10n.callBelowInviteLevel()])
    }

    /// Picking a screen preserves the exact reason that the conversation now refuses a call.
    @Test func screenSharingPlacementUsesTheConversationRefusal() async throws {
        // Arrange
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let room = open.rooms[0]
        let before = open.scene.prompts.informations.count

        // Act
        open.window.screenShareEnded(.placement(.belowInviteLevel), in: room, of: open.session)
        await open.scene.settle { open.scene.prompts.informations.count > before }
        let observed = Array(open.scene.prompts.informations.dropFirst(before))
        await open.close()

        // Assert
        #expect(observed == [L10n.callBelowInviteLevel()])
    }

}
