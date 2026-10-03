import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import Foundation
import Testing

/// The generated v1.19 predefined rules and how a ruleset fills, skips and reports rules (PN 1.6.2
/// "Defaults", "Unknown").
struct SpecDefaultRulesTests {
    /// Every generated definition equals, in canonical JSON and in order, the JSON block the spec gives for
    /// the rule under "Default Override Rules" and "Default Underride Rules" of `push.md`, and every one
    /// decodes as a valid rule.
    @Test func specDefaultRulesMatchTheSpecDefinitions() throws {
        // Arrange
        let text = try String(
            contentsOf: try PushFixtures.specDirectory().appending(path: "content/client-server-api/modules/push.md"), encoding: .utf8)
        let user = try UserId(PushFixtures.ownUser)

        // Act
        let specOverride = try SpecText.blocks(in: text, from: "##### Default Override Rules", to: "##### Default Underride Rules")
        let specUnderride = try SpecText.blocks(in: text, from: "##### Default Underride Rules", to: "#### Push Rules: API")
        let generatedOverride = try SpecDefaultRules.override.map { try SpecText.canonical($0.json) }
        let generatedUnderride = try SpecDefaultRules.underride.map { try SpecText.canonical($0.json) }
        let decoded = SpecDefaultRules.definitions(of: .override, for: user) + SpecDefaultRules.definitions(of: .underride, for: user)

        // Assert
        #expect(specOverride.count == 10)
        #expect(specUnderride.count == 5)
        #expect(generatedOverride == specOverride)
        #expect(generatedUnderride == specUnderride)
        #expect(try SpecDefaultRules.override.map(\.ruleId) == SpecText.ruleIds(specOverride))
        #expect(decoded.allSatisfy { if case .valid = $0 { true } else { false } })
    }

    /// With no server rules at all, the spec defaults decide: a mention of the user's ID highlights with the
    /// default sound, a notice is suppressed, an invite for the user notifies, an invite for someone else is
    /// a member event, and a two-member room's message has the one-to-one sound.
    @Test func specDefaultsAloneDecideByTheirIdsWithTheUserSubstituted() throws {
        // Arrange
        let rules = PushRuleset.specDefaults(for: try UserId(PushFixtures.ownUser))
        let mention = try PushFixtures.message(#"{"body": "hi", "m.mentions": {"user_ids": ["@alice:example.org"]}}"#)
        let notice = try PushFixtures.message(#"{"body": "hi", "msgtype": "m.notice"}"#)
        let inviteForMe = try PushFixtures.event(
            #"{"type": "m.room.member", "state_key": "@alice:example.org", "sender": "@bob:example.org", "content": {"membership": "invite"}}"#)
        let inviteForOther = try PushFixtures.event(
            #"{"type": "m.room.member", "state_key": "@carol:example.org", "sender": "@bob:example.org", "content": {"membership": "invite"}}"#)
        let plain = try PushFixtures.message(#"{"body": "hi"}"#)

        // Act
        let decisions = [
            PushFixtures.decide(mention, rules, try PushFixtures.context()),
            PushFixtures.decide(notice, rules, try PushFixtures.context()),
            PushFixtures.decide(inviteForMe, rules, try PushFixtures.context()),
            PushFixtures.decide(inviteForOther, rules, try PushFixtures.context()),
            PushFixtures.decide(plain, rules, try PushFixtures.context(members: .known(2))),
        ]

        // Assert
        #expect(rules.override.map(\.ruleId.rawValue) == SpecDefaultRules.override.map(\.ruleId))
        #expect(rules.underride.map(\.ruleId.rawValue) == SpecDefaultRules.underride.map(\.ruleId))
        #expect(decisions[0] == .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.is_user_mention"), sound: .standard, highlight: .highlight)))
        #expect(decisions[1] == .silent(.rule(try PushRuleId(".m.rule.suppress_notices"))))
        #expect(decisions[2] == .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.invite_for_me"), sound: .standard, highlight: .plain)))
        #expect(decisions[3] == .silent(.rule(try PushRuleId(".m.rule.member_event"))))
        #expect(decisions[4] == .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.room_one_to_one"), sound: .standard, highlight: .plain)))
    }

    /// A server set that lacks `.m.rule.suppress_edits` and `.m.rule.message` gets them back next to their
    /// spec neighbours, after the user's own rules, while the rules the server sent keep its order and its
    /// changed `enabled` state.
    @Test func missingPredefinedRulesAreFilledNextToTheirSpecNeighbours() throws {
        // Arrange
        let global = #"""
            {"override": [
              {"rule_id": "mine", "default": false, "enabled": true, "conditions": [{"kind": "event_match", "key": "type", "pattern": "x.y"}], "actions": []},
              {"rule_id": ".m.rule.master", "default": true, "enabled": false, "conditions": [], "actions": []},
              {"rule_id": ".m.rule.reaction", "default": true, "enabled": false, "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.reaction"}], "actions": []}
            ],
            "underride": [
              {"rule_id": ".m.rule.call", "default": true, "enabled": true, "conditions": [{"key": "type", "kind": "event_match", "pattern": "m.call.invite"}], "actions": ["notify", {"set_tweak": "sound", "value": "ring"}]},
              {"rule_id": ".m.rule.encrypted", "default": true, "enabled": true, "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.encrypted"}], "actions": ["notify"]}
            ]}
            """#

        // Act
        let rules = try PushFixtures.ruleset(global)

        // Assert
        #expect(
            rules.override.map(\.ruleId.rawValue) == [
                "mine", ".m.rule.master", ".m.rule.suppress_notices", ".m.rule.invite_for_me", ".m.rule.member_event", ".m.rule.is_user_mention",
                ".m.rule.is_room_mention", ".m.rule.tombstone", ".m.rule.reaction", ".m.rule.room.server_acl", ".m.rule.suppress_edits",
            ])
        #expect(
            rules.underride.map(\.ruleId.rawValue) == [
                ".m.rule.call", ".m.rule.encrypted_room_one_to_one", ".m.rule.room_one_to_one", ".m.rule.message", ".m.rule.encrypted",
            ])
        #expect(rules.override.first { $0.ruleId.rawValue == ".m.rule.reaction" }?.enablement == .disabled)
    }

    /// A content rule without `pattern`, an override with a malformed `room_member_count` and a rule without
    /// a rule ID are skipped while the rules around them keep notifying; a rule kind this build does not
    /// define is kept verbatim and not evaluated.
    @Test func malformedRulesAreSkippedAndTheOthersKeepNotifying() throws {
        // Arrange
        let global = #"""
            {"content": [
              {"rule_id": "nopattern", "default": false, "enabled": true, "actions": ["notify", {"set_tweak": "highlight"}]},
              {"rule_id": "tea", "default": false, "enabled": true, "pattern": "tea", "actions": ["notify", {"set_tweak": "sound", "value": "kettle"}]}
            ],
            "override": [
              {"rule_id": "badcount", "default": false, "enabled": true, "conditions": [{"kind": "room_member_count", "is": "about 3"}], "actions": ["notify"]},
              {"default": false, "enabled": true, "conditions": [], "actions": []},
              {"rule_id": "custom", "default": false, "enabled": true, "conditions": [{"kind": "org.example.future", "x": 1}], "actions": ["notify"]}
            ],
            "postcontent": [{"rule_id": "later", "default": false, "enabled": true, "actions": []}]}
            """#
        let event = try PushFixtures.message(#"{"body": "time for tea"}"#)

        // Act
        let rules = try PushFixtures.ruleset(global)
        let decision = PushFixtures.decide(event, rules, try PushFixtures.context(members: .known(3)))

        // Assert
        #expect(rules.content.map(\.ruleId.rawValue) == ["tea"])
        #expect(rules.override.prefix(2).map(\.ruleId.rawValue) == ["badcount", "custom"])
        #expect(decision == .notify(NotifyPresentation(rule: try PushRuleId("tea"), sound: .named("kettle"), highlight: .plain)))
        #expect(
            rules.unevaluatedKinds.map { String(decoding: $0.bytes, as: UTF8.self) } == [
                #"{"postcontent":[{"rule_id":"later","default":false,"enabled":true,"actions":[]}]}"#
            ])
    }

    /// A predefined rule whose actions differ from the spec (a server that made `.m.rule.message` sound) is
    /// used as sent and reported, and the historical `dont_notify` alone means silent.
    @Test func divergentPredefinedActionsAreUsedAsSentAndReported() throws {
        // Arrange
        let global = #"""
            {"underride": [
              {"rule_id": ".m.rule.message", "default": true, "enabled": true, "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.message"}], "actions": ["notify", {"set_tweak": "sound", "value": "default"}]}
            ],
            "override": [
              {"rule_id": ".m.rule.tombstone", "default": true, "enabled": true, "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.tombstone"}], "actions": ["dont_notify"]}
            ]}
            """#
        let tombstone = try PushFixtures.event(#"{"type": "m.room.tombstone", "state_key": "", "sender": "@bob:example.org", "content": {}}"#)

        // Act
        let rules = try PushFixtures.ruleset(global)
        let message = PushFixtures.decide(try PushFixtures.message(#"{"body": "x"}"#), rules, try PushFixtures.context())
        let upgrade = PushFixtures.decide(tombstone, rules, try PushFixtures.context())

        // Assert
        #expect(rules.divergencesFromSpecDefaults().map(\.rawValue) == [".m.rule.tombstone", ".m.rule.message"])
        #expect(message == .notify(NotifyPresentation(rule: try PushRuleId(".m.rule.message"), sound: .standard, highlight: .plain)))
        #expect(upgrade == .silent(.rule(try PushRuleId(".m.rule.tombstone"))))
    }
}

/// Reading the predefined rule blocks out of the spec text.
private enum SpecText {
    /// The canonical JSON of every ```json block between the headings `start` and `end`.
    static func blocks(in text: String, from start: String, to end: String) throws -> [String] {
        guard let lower = text.range(of: start)?.upperBound, let upper = text.range(of: end, range: lower..<text.endIndex)?.lowerBound else {
            throw FixtureError.specSectionMissing(start)
        }
        return try text[lower..<upper].matches(of: /```json\n(?<body>[\s\S]*?)```/).map { try canonical(String($0.output.body)) }
    }

    /// The canonical JSON of a JSON text.
    static func canonical(_ json: String) throws -> String {
        String(decoding: try CanonicalJSON.encode(try PushFixtures.view(json).value()), as: UTF8.self)
    }

    /// The `rule_id` of each canonical rule.
    static func ruleIds(_ rules: [String]) throws -> [String] {
        try rules.map { try PushFixtures.view($0).decode(String.self, at: "rule_id") }
    }
}
