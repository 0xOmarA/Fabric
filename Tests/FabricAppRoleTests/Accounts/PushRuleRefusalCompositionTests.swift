import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// A push-rule change the server refuses is said (third audit NO1). Before, a change counted as applied once it was
/// recorded: a refusal was never said, the control went back to what the server keeps, and the refused edit stayed a
/// failed head of its rule's lane, so every later change of the same rule waited behind it and never went out. Now each
/// edit is followed until the server took or refused it: a refusal comes back as a failure with the server's code, and
/// the refused edit is removed from its lane once read, so the next change of the rule goes out.
///
/// Hide Alerts on a room with no rule of its own writes the room's override rule (`RoomNotificationsCompositionTests`);
/// the server refuses the first `PUT` of it with `M_FORBIDDEN` and takes the next. Weaker oracle: the homeserver's
/// answers are scripted as a spec-following server sends them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PushRuleRefusalCompositionTests {
    /// The server's refusal of the first write.
    static let forbidden = #"{"errcode":"M_FORBIDDEN","error":"You may not change this rule."}"#

    /// The refusal is the change's answer, the room keeps its setting, and the same change made again goes out and is
    /// taken, leaving no failed edit behind.
    @Test func aRefusedRuleChangeIsSaidAndTheNextChangeOfTheRuleGoesOut() async throws {
        // Arrange
        let room = RoomNotificationsCompositionTests.room
        let rules = RoomNotificationsCompositionTests.rulesPath
        let override = RoomNotificationsCompositionTests.overridePath
        let sync = RoomNotificationsCompositionTests.syncPath
        let before = RoomNotificationsCompositionTests.ruleset()
        let after = RoomNotificationsCompositionTests.ruleset(override: [RoomNotificationsCompositionTests.muteRule])
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, sync, status: 200, body: RoomNotificationsCompositionTests.sync("s1", global: before))
            scene.transport.answer(.get, rules, status: 200, body: before)
            scene.transport.answerOnce(.put, override, status: 403, body: Self.forbidden)
            scene.transport.answer(.put, override, status: 200, body: "{}")
        }
        await open.waitUntilOwned()
        let notifications = open.session.surface.notifications

        // Act
        let refused = await open.scene.settled { await notifications.apply(.mute, to: room) }
        let afterRefusal = try await notifications.state(of: room)
        open.scene.transport.answer(.get, rules, status: 200, body: after, onceStarted: .put, override)
        open.scene.transport.answer(.get, sync, status: 200, body: RoomNotificationsCompositionTests.sync("s2", global: after), onceStarted: .put, override)
        let again = await open.scene.settled { await notifications.apply(.mute, to: room) }
        await RoomNotificationsCompositionTests.untilStored(after, in: open)
        let states = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) { states in
            !states.contains { RoomNotificationsCompositionTests.liveIntentStates.contains($0) }
        }
        let afterAgain = try await notifications.state(of: room)
        let puts = open.scene.transport.count(.put, override)
        let footerRefusals = open.session.health.tiers.lines.filter { if case .changeNotSaved = $0 { true } else { false } }
        await open.close()

        // Assert
        #expect(refused == .failed(.connection(.refused(.forbidden))))
        #expect(afterRefusal.setting == .defaultSetting)
        #expect(again == .applied)
        #expect(puts == 2)
        #expect(!states.contains(IntentState.failed.rawValue), "\(states)")
        #expect(afterAgain.setting == .mute)
        #expect(footerRefusals.isEmpty)
    }
}
