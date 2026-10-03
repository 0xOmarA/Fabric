import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Open protocol enums keep values this build does not know and re-encode them unchanged (backbone 8.2,
/// 8.3).
struct OpenEnumRoundTripTests {
    /// Unknown push rule kinds, condition kinds, actions and tweaks, relation types, receipt types and room
    /// versions decode into their `unknown` cases with the exact text and re-encode to the same canonical
    /// JSON.
    @Test func unknownEnumValuesRoundTripVerbatim() throws {
        // Arrange
        let pushRules = #"""
            {"override":[{"rule_id":"org.example.rule","default":false,"enabled":true,
            "conditions":[{"kind":"org.example.condition","x":[1,{"y":null}]},{"kind":"event_match","key":"type","pattern":"m.*"}],
            "actions":["notify","org.example.action",{"set_tweak":"org.example.tweak","value":{"deep":true}},{"set_tweak":"sound","value":"default","extra":1}]}],
            "postcontent":[{"rule_id":"later","default":false,"enabled":true,"actions":[]}],
            "content":[],"room":[],"sender":[],"underride":[]}
            """#
        let relatesTo = #"{"rel_type":"org.example.relation","event_id":"$target","org.example.key":["a"]}"#
        let receiptType = #""org.example.receipt""#
        let roomVersion = #""org.example.v1""#
        let ruleKind = #""postcontent""#

        // Act
        let decodedRules = try PushRulesetDefinition(json: try JSONFixture.view(pushRules))
        let decodedRelation = try RelatesTo(json: try JSONFixture.view(relatesTo))
        let decodedReceipt = try ReceiptType(json: try JSONFixture.view(receiptType))
        let decodedVersion = try RoomVersion(json: try JSONFixture.view(roomVersion))
        let decodedKind = try PushRuleKind(json: try JSONFixture.view(ruleKind))
        let rule = try #require(decodedRules.override.first.flatMap(\.validValue))

        // Assert
        #expect(try JSONFixture.canonical(decodedRules.jsonValue()) == JSONFixture.canonical(pushRules))
        #expect(try JSONFixture.canonical(decodedRelation.jsonValue()) == JSONFixture.canonical(relatesTo))
        #expect(try JSONFixture.canonical(decodedReceipt.jsonValue()) == JSONFixture.canonical(receiptType))
        #expect(try JSONFixture.canonical(decodedVersion.jsonValue()) == JSONFixture.canonical(roomVersion))
        #expect(try JSONFixture.canonical(decodedKind.jsonValue()) == JSONFixture.canonical(ruleKind))
        #expect(decodedRelation.relation == .unknown(type: "org.example.relation", target: try EventId("$target")))
        #expect(decodedReceipt == .unknown("org.example.receipt"))
        #expect(decodedVersion == .unknown(try RoomVersionId("org.example.v1")))
        #expect(decodedKind == .unknown("postcontent"))
        #expect(decodedRules.unknownKinds.keys == ["postcontent"])
        #expect(rule.actions[1] == .unknown("org.example.action"))
        #expect(rule.actions[2] == .setTweak(.other(name: "org.example.tweak", value: .given(["deep": true]))))
        #expect(rule.actions[3] == .unknown(["set_tweak": "sound", "value": "default", "extra": 1]))
        guard case .conditions(let conditions) = rule.criteria else {
            Issue.record("override rule without conditions")
            return
        }
        #expect(conditions.map(\.isUnrecognized) == [true, false])
    }
}

/// Inspection of decoded items in tests.
extension Decoded {
    /// The value of a valid item.
    var validValue: Value? {
        guard case .valid(let value, _) = self else {
            return nil
        }
        return value
    }

    /// Whether the item was decoded as unrecognised.
    var isUnrecognized: Bool {
        guard case .unrecognized = self else {
            return false
        }
        return true
    }
}
