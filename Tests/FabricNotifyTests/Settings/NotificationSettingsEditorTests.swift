import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricPush
import FabricSync
import FabricWork
import Testing

/// `NotificationSettingsEditor` (PN 1.12): minimal push-rule edits computed from the latest rules, never a catch-all
/// override, nothing for a setting the rules already hold.
struct NotificationSettingsEditorTests {
    /// The user.
    static let me = try! UserId("@me:example.org")
    /// A room.
    static let room = try! RoomId("!lounge:example.org")

    /// The ruleset of a `global` object.
    static func ruleset(_ global: JSONValue) throws -> PushRuleset {
        let definition = try JSONDocument.parse(global.encoded()).root.decode(PushRulesetDefinition.self)
        return PushRuleset(definition, ownUserId: me)
    }

    /// The JSON of one rule.
    static func rule(_ id: String, actions: JSONValue, enabled: Bool = true, extra: [JSONObject.Member] = []) -> JSONValue {
        .object(JSONObject(members: [
            JSONObject.Member(key: "rule_id", value: .string(id)), JSONObject.Member(key: "default", value: .bool(id.hasPrefix("."))),
            JSONObject.Member(key: "enabled", value: .bool(enabled)), JSONObject.Member(key: "actions", value: actions),
        ] + extra))
    }

    /// Rules where the room has a mute override and `.m.rule.message` is enabled.
    static func mutedRoomRules() throws -> PushRuleset {
        let mute = rule(
            room.rawValue, actions: [],
            extra: [JSONObject.Member(key: "conditions", value: [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]])])
        let message = rule(".m.rule.message", actions: ["notify"], extra: [JSONObject.Member(key: "conditions", value: [])])
        return try ruleset(["override": [mute], "underride": [message], "content": [], "room": [], "sender": []])
    }

    /// The edits of each choice on rules with a muted room: a room's level replaces the mute with a room rule (no
    /// actions for mentions and keywords), mute adds nothing more, default removes the mute, group mentions-only
    /// disables the two group underrides that exist or not, and a keyword adds one highlighting content rule.
    @Test func settingEditsAreMinimal() throws {
        // Arrange
        let rules = try Self.mutedRoomRules()
        let roomTarget = PushRuleTarget(kind: .room, rule: SharedDocumentKey.RuleID(Self.room.rawValue))
        let muteTarget = PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID(Self.room.rawValue))

        // Act
        let mentions = NotificationSettingsEditor.edits(for: .room(Self.room, .mentionsAndKeywords), rules: rules)
        let mute = NotificationSettingsEditor.edits(for: .room(Self.room, .mute), rules: rules)
        let reset = NotificationSettingsEditor.edits(for: .room(Self.room, .defaultSetting), rules: rules)
        let group = NotificationSettingsEditor.edits(for: .groupRooms(.mentionsAndKeywordsOnly), rules: rules)
        let keyword = NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: rules)
        let setting = NotificationSettingsEditor.roomSetting(of: Self.room, rules: rules)

        // Assert
        #expect(mentions == [.pushRule(roomTarget, .add(PushRuleBody(actions: [], conditions: nil, pattern: nil), .unspecified)), .pushRule(muteTarget, .delete)])
        #expect(mute.isEmpty)
        #expect(reset == [.pushRule(muteTarget, .delete)])
        #expect(group.contains(.pushRule(PushRuleTarget(kind: .underride, rule: SharedDocumentKey.RuleID(".m.rule.message")), .setEnabled(.disabled))))
        #expect(group.contains(.pushRule(PushRuleTarget(kind: .underride, rule: SharedDocumentKey.RuleID(".m.rule.encrypted")), .setEnabled(.disabled))))
        #expect(keyword.count == 1)
        #expect(setting == .mute)
        #expect(!NotificationSettingsEditor.everythingOff(rules))
    }

    /// Choices the rules already hold produce no edit: an existing keyword, a removed keyword that is absent, and
    /// "everything off" disabled when `.m.rule.master` is already off.
    @Test func settingTheRulesAlreadyHoldEditsNothing() throws {
        // Arrange
        let keyword = Self.rule(
            "cake", actions: ["notify"], extra: [JSONObject.Member(key: "pattern", value: "cake")])
        let master = Self.rule(".m.rule.master", actions: [], enabled: false, extra: [JSONObject.Member(key: "conditions", value: [])])
        let rules = try Self.ruleset(["override": [master], "underride": [], "content": [keyword], "room": [], "sender": []])

        // Act
        let add = NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: rules)
        let remove = NotificationSettingsEditor.edits(for: .removeKeyword("pie"), rules: rules)
        let off = NotificationSettingsEditor.edits(for: .disableEverythingOff, rules: rules)
        let removeExisting = NotificationSettingsEditor.edits(for: .removeKeyword("cake"), rules: rules)

        // Assert
        #expect(add.isEmpty)
        #expect(remove.isEmpty)
        #expect(off.isEmpty)
        #expect(removeExisting == [.pushRule(PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("cake")), .delete)])
    }
}
