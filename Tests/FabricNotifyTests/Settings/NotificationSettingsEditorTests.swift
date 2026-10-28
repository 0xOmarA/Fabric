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

    /// A content rule of `pattern` under `id`, enabled or not, with `actions`.
    static func keywordRule(_ id: String, pattern: String, enabled: Bool = true, actions: JSONValue = ["notify", ["set_tweak": "highlight"]]) -> JSONValue {
        rule(id, actions: actions, enabled: enabled, extra: [JSONObject.Member(key: "pattern", value: .string(pattern))])
    }

    /// Rules holding only the content rules `content`.
    static func contentRules(_ content: [JSONValue]) throws -> PushRuleset {
        try ruleset(["override": [], "underride": [], "content": .array(content), "room": [], "sender": []])
    }

    /// The one rule `edits` adds: its target and body; `nil` when the edits are not exactly one add.
    static func added(_ edits: [SharedDocumentEdit]) -> AddedRule? {
        guard edits.count == 1, case .pushRule(let target, .add(let body, _))? = edits.first else {
            return nil
        }
        return AddedRule(target: target, body: body)
    }

    /// Keywords the spec forbids as rule IDs (a leading dot is reserved for server-default rules; slashes and
    /// backslashes are not allowed) are added under a rule ID that passes the spec's rule and differs for each, while
    /// the rule's pattern is the typed text itself.
    @Test func keywordWithReservedCharactersGetsAValidRuleId() throws {
        // Arrange
        let rules = try Self.contentRules([])
        let keywords = [".net", "c/c++", "a\\b"]

        // Act
        let added = keywords.map { Self.added(NotificationSettingsEditor.edits(for: .addKeyword($0), rules: rules)) }

        // Assert
        let ids = added.compactMap { $0?.target.rule.rawValue }
        #expect(ids.count == 3)
        #expect(ids.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("/") && !$0.contains("\\") }, "\(ids)")
        #expect(Set(ids).count == 3)
        #expect(added.map { $0?.target.kind } == [.content, .content, .content])
        #expect(added.map { $0?.body.pattern } == keywords)
        #expect(!SharedDocumentKey.RuleID.isUserDefinable(".net"))
        #expect(!SharedDocumentKey.RuleID.isUserDefinable("c/c++"))
        #expect(!SharedDocumentKey.RuleID.isUserDefinable("a\\b"))
        #expect(!SharedDocumentKey.RuleID.isUserDefinable(""))
    }

    /// A keyword the spec allows as a rule ID keeps itself as the ID, as other clients write it, with the keyword's
    /// actions; when another pattern's rule already holds that ID, the new rule takes a derived ID instead of
    /// replacing it.
    @Test func plainKeywordKeepsItselfAsRuleId() throws {
        // Arrange
        let empty = try Self.contentRules([])
        let taken = try Self.contentRules([Self.keywordRule("cake", pattern: "pie")])

        // Act
        let plain = Self.added(NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: empty))
        let beside = Self.added(NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: taken))

        // Assert
        #expect(plain?.target == PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("cake")))
        #expect(plain?.body == PushRuleBody(actions: ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]], conditions: nil, pattern: "cake"))
        #expect(beside?.body.pattern == "cake")
        #expect(beside.map { $0.target.rule.rawValue != "cake" && SharedDocumentKey.RuleID.isUserDefinable($0.target.rule.rawValue) } == true)
    }

    /// A rule another client stored for the same pattern, under another ID and in another case, makes adding the
    /// keyword a no-op instead of a second rule.
    @Test func addingAnExistingPatternUnderAnotherIdAddsNothing() throws {
        // Arrange
        let rules = try Self.contentRules([Self.keywordRule("Y2FrZQ", pattern: "Cake")])

        // Act
        let edits = NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: rules)

        // Assert
        #expect(edits.isEmpty)
    }

    /// The existing rule of a keyword is switched back on when disabled, and given the keyword's actions when it does
    /// not notify, instead of a second rule being added.
    @Test func addingADisabledKeywordReEnablesIt() throws {
        // Arrange
        let disabled = try Self.contentRules([Self.keywordRule("Y2FrZQ", pattern: "cake", enabled: false)])
        let silent = try Self.contentRules([Self.keywordRule("pie", pattern: "pie", actions: ["dont_notify"])])
        let cake = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("Y2FrZQ"))
        let pie = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("pie"))
        let actions: [JSONValue] = ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]]

        // Act
        let enabling = NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: disabled)
        let notifying = NotificationSettingsEditor.edits(for: .addKeyword("pie"), rules: silent)

        // Assert
        #expect(enabling == [.pushRule(cake, .setEnabled(.enabled))])
        #expect(notifying == [.pushRule(pie, .setActions(actions))])
    }

    /// Removing a keyword deletes every content rule of that pattern, whatever its ID (the keyword's own, a derived one,
    /// another client's), and leaves other patterns and server-default rules alone.
    @Test func removeKeywordDeletesTheRuleWithThatPatternWhateverItsId() throws {
        // Arrange
        let rules = try Self.contentRules([
            Self.keywordRule("Lm5ldA", pattern: ".net"), Self.keywordRule("dotnet", pattern: ".NET", enabled: false),
            Self.keywordRule("cake", pattern: "cake"), Self.keywordRule(".m.rule.contains_user_name", pattern: ".net"),
        ])

        // Act
        let edits = NotificationSettingsEditor.edits(for: .removeKeyword(".net"), rules: rules)

        // Assert
        #expect(edits == [
            .pushRule(PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("Lm5ldA")), .delete),
            .pushRule(PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID("dotnet")), .delete),
        ])
    }

    /// Matrix globs have no escape (appendices, "Glob-style matching"), so a keyword's `*` and `?` reach the pattern
    /// unchanged and stay wildcards; they are allowed in a rule ID, so the keyword is its own ID.
    @Test func wildcardsInAKeywordPassThroughUnchanged() throws {
        // Arrange
        let rules = try Self.contentRules([])

        // Act
        let added = Self.added(NotificationSettingsEditor.edits(for: .addKeyword("deploy*?"), rules: rules))

        // Assert
        #expect(added?.body.pattern == "deploy*?")
        #expect(added?.target.rule.rawValue == "deploy*?")
    }

    /// A keyword the spec forbids as a rule ID takes the unpadded URL-safe base64 of its UTF-8 bytes (`-` and `_` where
    /// standard base64 has `+` and `/`, no `=`), so other clients that derive the same way agree on it.
    @Test func derivedKeywordRuleIdIsUnpaddedURLSafeBase64OfTheKeyword() throws {
        // Arrange
        let rules = try Self.contentRules([])
        let keywords = [".net", "c/c++", ".??", ".~~", "über/x"]

        // Act
        let ids = keywords.map { Self.added(NotificationSettingsEditor.edits(for: .addKeyword($0), rules: rules))?.target.rule.rawValue }

        // Assert
        #expect(ids == ["Lm5ldA", "Yy9jKys", "Lj8_", "Ln5-", "w7xiZXIveA"])
    }

    /// When the derived ID is already taken by a rule of another pattern, the new rule takes the first free of `-2`,
    /// `-3` and so on after it, never replacing the rule that holds the ID.
    @Test func derivedKeywordRuleIdTakesTheFirstFreeNumberedSuffix() throws {
        // Arrange
        let once = try Self.contentRules([Self.keywordRule("Lm5ldA", pattern: "dotnet")])
        let twice = try Self.contentRules([Self.keywordRule("Lm5ldA", pattern: "dotnet"), Self.keywordRule("Lm5ldA-2", pattern: "net core")])
        let gap = try Self.contentRules([Self.keywordRule("Lm5ldA", pattern: "dotnet"), Self.keywordRule("Lm5ldA-3", pattern: "net core")])

        // Act
        let second = Self.added(NotificationSettingsEditor.edits(for: .addKeyword(".net"), rules: once))
        let third = Self.added(NotificationSettingsEditor.edits(for: .addKeyword(".net"), rules: twice))
        let gapped = Self.added(NotificationSettingsEditor.edits(for: .addKeyword(".net"), rules: gap))

        // Assert
        #expect(second?.target.rule.rawValue == "Lm5ldA-2")
        #expect(third?.target.rule.rawValue == "Lm5ldA-3")
        #expect(gapped?.target.rule.rawValue == "Lm5ldA-2")
        #expect([second, third, gapped].map { $0?.body.pattern } == [".net", ".net", ".net"])
    }
}

/// One rule an edit list adds.
struct AddedRule: Equatable {
    /// Where it goes.
    let target: PushRuleTarget
    /// What it holds.
    let body: PushRuleBody
}
