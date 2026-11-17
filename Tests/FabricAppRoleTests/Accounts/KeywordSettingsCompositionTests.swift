import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// Keywords added through the notification pane's backend as the production window composes it (PN 1.12;
/// `pushrules.yaml` setPushRule `ruleId`, `push.md` content rules): `NotificationSettingsBackend` over the shown account's
/// surface records the keyword's shared-document edit, and the owner sends it as the spec's per-rule `PUT` of a content
/// rule whose ID the spec allows and whose pattern is the typed keyword. Weaker oracle: the homeserver's answers are
/// scripted as a spec-following server sends them, the read-back and the sync echo switching to the ruleset with the
/// new rule once its `PUT` starts.
///
/// No wait has a clock or a time limit: the test waits for the write's request on the wire (`firstWrite(under:)`), then
/// for the echo of the new rule in the store and for the edit's intent to have no live row at the account's commits
/// (a succeeded edit deletes its row), so the count of `PUT`s is final when it is read.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeywordSettingsCompositionTests {
    /// The content rule the keyword ".net" is written to: the unpadded URL-safe base64 of its bytes, because a rule ID
    /// may not start with a dot.
    static let dotNetRulePath = "/_matrix/client/v3/pushrules/global/content/Lm5ldA"
    /// The rule as the server holds it after the write.
    static let dotNetRule =
        #"{"rule_id":"Lm5ldA","default":false,"enabled":true,"pattern":".net","actions":["notify",{"set_tweak":"sound","value":"default"},{"set_tweak":"highlight"}]}"#

    /// Adding the keyword ".net" through the backend the Settings window builds sends exactly one `PUT` of a content rule
    /// under the derived ID "Lm5ldA", with ".net" as its pattern and notify, the default sound and highlight as its
    /// actions, instead of a `PUT` under ".net" that the spec forbids and servers refuse.
    @Test func addingADotKeywordThroughTheSettingsBackendPutsAContentRuleUnderItsDerivedId() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            RoomNotificationsCompositionTests.script(
                scene.transport, before: RoomNotificationsCompositionTests.ruleset(),
                after: RoomNotificationsCompositionTests.ruleset(content: [Self.dotNetRule]), put: Self.dotNetRulePath)
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let process = try #require(open.composition.process)
        let backend = NotificationSettingsBackend(
            user: surface.account.userId, readers: surface.readers, feed: surface.feed, commands: surface.commands, owner: surface.owner,
            preferences: process.preferences)

        // Act
        let outcome = await open.scene.settled { await backend.apply(.rule(.addKeyword(".net"))) }
        let write = await open.scene.transport.firstWrite(under: RoomNotificationsCompositionTests.rulesPath)
        let states = try await Self.editStates(in: open, afterEchoOf: write)
        let puts = open.scene.transport.requests(.put, Self.dotNetRulePath)
        await open.close()

        // Assert
        #expect(outcome == .applied)
        #expect(write?.method == .put)
        #expect(write?.path == Self.dotNetRulePath)
        #expect(states?.allSatisfy { $0 == IntentState.succeeded.rawValue } == true, "\(String(describing: states))")
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(write).seen.body).root
        #expect(try body.decode(String.self, at: "pattern") == ".net")
        #expect(
            try body.decode(JSONValue.self, at: "actions") == ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]])
    }

    /// The states of the account's shared-document edits once the echo of the new rule reached the store and no edit
    /// row is still at work, when `write` is the expected `PUT`; `nil` without waiting when the write went elsewhere or
    /// none was seen. The echo comes only after the `PUT` started, so the edit existed by then, and a reading without a
    /// live row means it ended.
    static func editStates(in open: OpenWindow, afterEchoOf write: StartedWrite?) async throws -> [Int64]? {
        guard write?.path == dotNetRulePath else {
            return nil
        }
        await RoomNotificationsCompositionTests.untilStored(RoomNotificationsCompositionTests.ruleset(content: [dotNetRule]), in: open)
        return try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) { states in
            !states.contains { RoomNotificationsCompositionTests.liveIntentStates.contains($0) }
        }
    }
}
