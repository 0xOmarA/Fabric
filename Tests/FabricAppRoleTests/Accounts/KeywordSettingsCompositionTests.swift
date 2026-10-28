import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricTestScratchTesting
import FabricUI
import Testing

/// Keywords added through the notification pane's backend as the production window composes it (PN 1.12;
/// `pushrules.yaml` setPushRule `ruleId`, `push.md` content rules): `NotificationSettingsBackend` over the shown account's
/// surface records the keyword's shared-document edit, and the owner sends it as the spec's per-rule `PUT` of a content
/// rule whose ID the spec allows and whose pattern is the typed keyword. Weaker oracle: the homeserver's answers are
/// scripted as a spec-following server sends them.
///
/// No wait has a clock or a time limit: the test waits for the write's request on the wire (`firstWrite(under:)`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeywordSettingsCompositionTests {
    /// The content rule the keyword ".net" is written to: the unpadded URL-safe base64 of its bytes, because a rule ID
    /// may not start with a dot.
    static let dotNetRulePath = "/_matrix/client/v3/pushrules/global/content/Lm5ldA"

    /// Adding the keyword ".net" through the backend the Settings window builds sends exactly one `PUT` of a content rule
    /// under the derived ID "Lm5ldA", with ".net" as its pattern and notify, the default sound and highlight as its
    /// actions, instead of a `PUT` under ".net" that the spec forbids and servers refuse.
    @Test func addingADotKeywordThroughTheSettingsBackendPutsAContentRuleUnderItsDerivedId() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            let rules = RoomNotificationsCompositionTests.ruleset()
            scene.transport.answer(.get, RoomNotificationsCompositionTests.syncPath, status: 200, body: RoomNotificationsCompositionTests.sync("s1", global: rules))
            scene.transport.answer(.get, RoomNotificationsCompositionTests.rulesPath, status: 200, body: rules)
            scene.transport.answer(.put, Self.dotNetRulePath, status: 200, body: "{}")
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let process = try #require(open.composition.process)
        let backend = NotificationSettingsBackend(
            user: surface.account.userId, readers: surface.readers, commands: surface.commands, owner: surface.owner, preferences: process.preferences)

        // Act
        let outcome = await backend.apply(.rule(.addKeyword(".net")))
        let write = await open.scene.transport.firstWrite(under: RoomNotificationsCompositionTests.rulesPath)
        let puts = open.scene.transport.requests(.put, Self.dotNetRulePath)
        await open.close()

        // Assert
        #expect(outcome == .applied)
        #expect(write?.method == .put)
        #expect(write?.path == Self.dotNetRulePath)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(write).seen.body).root
        #expect(try body.decode(String.self, at: "pattern") == ".net")
        #expect(
            try body.decode(JSONValue.self, at: "actions") == ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]])
    }
}
