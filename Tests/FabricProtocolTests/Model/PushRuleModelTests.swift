import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// The push-rule data model (spec `push_rule.yaml`, `push_condition.yaml`, `push.md` "Actions").
struct PushRuleModelTests {
    /// A malformed rule never hides its neighbours: it is kept with its bytes and the reason.
    @Test func malformedRuleIsIsolatedFromItsNeighbours() throws {
        // Arrange
        let view = try JSONFixture.view(
            #"{"content":[{"rule_id":"a","default":false,"enabled":true,"actions":["notify"]},{"rule_id":"b","default":false,"enabled":true,"pattern":"cake","actions":["notify"]}]}"#)

        // Act
        let ruleset = try PushRulesetDefinition(json: view)

        // Assert
        guard case .malformed(_, let error) = ruleset.content[0] else {
            Issue.record("expected the first rule to be malformed")
            return
        }
        #expect(error.failure == .missingKey("pattern"))
        #expect(ruleset.content[1].validValue?.criteria == .pattern("cake"))
        #expect(ruleset.content[1].validValue?.ruleId == (try PushRuleId("b")))
    }

    /// Each condition kind decodes its parameters; a known kind with bad parameters is malformed.
    @Test func conditionsDecodeTheirParameters() throws {
        // Arrange
        let views = try [
            #"{"kind":"event_match","key":"content.body","pattern":"*cake*"}"#,
            #"{"kind":"event_property_is","key":"content.m\\.relates_to","value":null}"#,
            #"{"kind":"event_property_contains","key":"content.m\\.mentions.user_ids","value":"@a:fabric.test"}"#,
            #"{"kind":"room_member_count","is":"<=2"}"#, #"{"kind":"sender_notification_permission","key":"room"}"#,
            #"{"kind":"contains_display_name"}"#, #"{"kind":"event_property_is","key":"x","value":1.5}"#,
        ].map(JSONFixture.view)

        // Act
        let decoded = views.map { Decoded<PushConditionDefinition>.decode(from: $0) }

        // Assert
        #expect(decoded[0].validValue == .eventMatch(key: "content.body", pattern: "*cake*"))
        #expect(decoded[1].validValue == .eventPropertyIs(key: #"content.m\.relates_to"#, value: .null))
        #expect(decoded[2].validValue == .eventPropertyContains(key: #"content.m\.mentions.user_ids"#, value: .string("@a:fabric.test")))
        #expect(decoded[3].validValue?.memberCount?.comparison == .lessOrEqual)
        #expect(decoded[3].validValue?.memberCount?.count == 2)
        #expect(decoded[4].validValue == .senderNotificationPermission(key: "room"))
        #expect(decoded[5].validValue == .containsDisplayName)
        guard case .malformed(_, let error) = decoded[6] else {
            Issue.record("expected a malformed condition")
            return
        }
        #expect(error.path == [.key("value")])
    }

    /// Member count predicates follow the spec grammar and compare as their prefix says.
    @Test func memberCountPredicatesParseAndHold() throws {
        // Arrange
        let texts = ["2", "==2", "<10", ">=3"]

        // Act
        let predicates = try texts.map { try MemberCountPredicate($0) }

        // Assert
        #expect(predicates.map(\.text) == texts)
        #expect(predicates.map { $0.holds(for: 2) } == [true, true, true, false])
        #expect(predicates.map { $0.holds(for: 3) } == [false, false, true, true])
        #expect(throws: JSONDecodingError.self) { try MemberCountPredicate("=2") }
        #expect(throws: JSONDecodingError.self) { try MemberCountPredicate("-1") }
    }

    /// Actions decode notify, the deprecated actions and the sound and highlight tweaks.
    @Test func actionsDecodeTweaks() throws {
        // Arrange
        let views = try [
            #""notify""#, #""dont_notify""#, #""coalesce""#, #"{"set_tweak":"sound","value":"ring"}"#, #"{"set_tweak":"highlight"}"#,
            #"{"set_tweak":"highlight","value":false}"#, #"{"set_tweak":"sound","value":5}"#,
        ].map(JSONFixture.view)

        // Act
        let actions = try views.map { try PushAction(json: $0) }

        // Assert
        #expect(
            actions == [
                .notify, .dontNotify, .coalesce, .setTweak(.sound("ring")), .setTweak(.highlight(.omitted)),
                .setTweak(.highlight(.given(.off))), .unknown(["set_tweak": "sound", "value": 5]),
            ])
    }
}

/// Inspection of member count conditions in tests.
extension PushConditionDefinition {
    /// The predicate of a `room_member_count` condition.
    var memberCount: MemberCountPredicate? {
        guard case .roomMemberCount(let predicate) = self else {
            return nil
        }
        return predicate
    }
}
