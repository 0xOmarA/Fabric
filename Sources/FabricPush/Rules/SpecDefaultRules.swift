// Generated from the Matrix specification v1.19, `content/client-server-api/modules/push.md`, section
// "Predefined Rules": every rule definition is the spec's JSON block, in the spec's order, verbatim apart from
// indentation. Do not edit by hand; `SpecDefaultRulesTests` re-extracts the blocks from the spec text and
// fails on any difference.

package import FabricCore
package import FabricJSON
package import FabricProtocol

/// The predefined push rules of Matrix v1.19 (spec "Predefined Rules"), used to fill rule IDs missing from
/// the server's set for Fabric's own evaluation only, never written back (PN 1.6.2 "Defaults"), and to
/// report predefined rules whose actions differ from the spec (N11).
///
/// The definitions are decoded by the same `PushRuleDefinition` decoder as the server's rules, so a default
/// and a server rule with the same bytes are the same rule. The spec writes `[the user's Matrix ID]` where
/// the account's user ID goes (`.m.rule.invite_for_me`, `.m.rule.is_user_mention`); `definitions(of:for:)`
/// substitutes it as a JSON string.
///
/// ```swift
/// let overrides = SpecDefaultRules.definitions(of: .override, for: ownUserId)
/// ```
package enum SpecDefaultRules {
    /// The placeholder the spec writes in place of the user's ID.
    package static let userIdPlaceholder = "[the user's Matrix ID]"

    /// The rules of `kind` decoded for `user`, in spec order; v1.19 defines override and underride rules
    /// only. A definition that does not parse (which `SpecDefaultRulesTests` rules out) is `malformed`.
    package static func definitions(of kind: PushRuleKind, for user: UserId) -> [Decoded<PushRuleDefinition>] {
        texts(of: kind).map { $0.definition(kind: kind, for: user) }
    }

    /// The rule texts of `kind`, in spec order.
    package static func texts(of kind: PushRuleKind) -> [SpecRuleText] {
        switch kind {
        case .override: override
        case .underride: underride
        case .content, .room, .sender, .unknown: []
        }
    }

    /// Whether `ruleId` names a predefined rule of `kind`.
    package static func isPredefined(_ ruleId: PushRuleId, kind: PushRuleKind) -> Bool {
        texts(of: kind).contains { $0.ruleId.utf8.elementsEqual(ruleId.rawValue.utf8) }
    }
}

/// The definitions, extracted from the spec.
extension SpecDefaultRules {
    /// Default override rules, in spec order.
    package static let override: [SpecRuleText] = [
        SpecRuleText(
            ruleId: ".m.rule.master",
            json: #"""
                {
                    "rule_id": ".m.rule.master",
                    "default": true,
                    "enabled": false,
                    "conditions": [],
                    "actions": []
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.suppress_notices",
            json: #"""
                {
                    "rule_id": ".m.rule.suppress_notices",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_match",
                            "key": "content.msgtype",
                            "pattern": "m.notice"
                        }
                    ],
                    "actions": []
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.invite_for_me",
            json: #"""
                {
                    "rule_id": ".m.rule.invite_for_me",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "key": "type",
                            "kind": "event_match",
                            "pattern": "m.room.member"
                        },
                        {
                            "key": "content.membership",
                            "kind": "event_match",
                            "pattern": "invite"
                        },
                        {
                            "key": "state_key",
                            "kind": "event_match",
                            "pattern": "[the user's Matrix ID]"
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "sound",
                            "value": "default"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.member_event",
            json: #"""
                {
                    "rule_id": ".m.rule.member_event",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "key": "type",
                            "kind": "event_match",
                            "pattern": "m.room.member"
                        }
                    ],
                    "actions": []
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.is_user_mention",
            json: #"""
                {
                    "rule_id": ".m.rule.is_user_mention",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_property_contains",
                            "key": "content.m\\.mentions.user_ids",
                            "value": "[the user's Matrix ID]"
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "sound",
                            "value": "default"
                        },
                        {
                            "set_tweak": "highlight"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.is_room_mention",
            json: #"""
                {
                    "rule_id": ".m.rule.is_room_mention",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_property_is",
                            "key": "content.m\\.mentions.room",
                            "value": true
                        },
                        {
                            "kind": "sender_notification_permission",
                            "key": "room"
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "highlight"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.tombstone",
            json: #"""
                {
                    "rule_id": ".m.rule.tombstone",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.room.tombstone"
                        },
                        {
                            "kind": "event_match",
                            "key": "state_key",
                            "pattern": ""
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "highlight"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.reaction",
            json: #"""
                {
                    "rule_id": ".m.rule.reaction",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.reaction"
                        }
                    ],
                    "actions": []
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.room.server_acl",
            json: #"""
                {
                    "rule_id": ".m.rule.room.server_acl",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.room.server_acl"
                        },
                        {
                            "kind": "event_match",
                            "key": "state_key",
                            "pattern": ""
                        }
                    ],
                    "actions": []
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.suppress_edits",
            json: #"""
                {
                    "rule_id": ".m.rule.suppress_edits",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_property_is",
                            "key": "content.m\\.relates_to.rel_type",
                            "value": "m.replace"
                        }
                    ],
                    "actions": []
                }
                """#),
    ]

    /// Default underride rules, in spec order.
    package static let underride: [SpecRuleText] = [
        SpecRuleText(
            ruleId: ".m.rule.call",
            json: #"""
                {
                    "rule_id": ".m.rule.call",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "key": "type",
                            "kind": "event_match",
                            "pattern": "m.call.invite"
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "sound",
                            "value": "ring"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.encrypted_room_one_to_one",
            json: #"""
                {
                    "rule_id": ".m.rule.encrypted_room_one_to_one",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "room_member_count",
                            "is": "2"
                        },
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.room.encrypted"
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "sound",
                            "value": "default"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.room_one_to_one",
            json: #"""
                {
                    "rule_id": ".m.rule.room_one_to_one",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "room_member_count",
                            "is": "2"
                        },
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.room.message"
                        }
                    ],
                    "actions": [
                        "notify",
                        {
                            "set_tweak": "sound",
                            "value": "default"
                        }
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.message",
            json: #"""
                {
                    "rule_id": ".m.rule.message",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.room.message"
                        }
                    ],
                    "actions": [
                        "notify"
                    ]
                }
                """#),
        SpecRuleText(
            ruleId: ".m.rule.encrypted",
            json: #"""
                {
                    "rule_id": ".m.rule.encrypted",
                    "default": true,
                    "enabled": true,
                    "conditions": [
                        {
                            "kind": "event_match",
                            "key": "type",
                            "pattern": "m.room.encrypted"
                        }
                    ],
                    "actions": [
                        "notify"
                    ]
                }
                """#),
    ]
}

/// One predefined rule as the spec writes it.
package struct SpecRuleText: Sendable {
    /// The rule ID.
    package let ruleId: String
    /// The spec's JSON definition, with the user ID placeholder.
    package let json: String

    /// The definition decoded as a rule of `kind`, the placeholder replaced by `user`'s ID.
    package func definition(kind: PushRuleKind, for user: UserId) -> Decoded<PushRuleDefinition> {
        let quotedPlaceholder = String(decoding: JSONValue.string(SpecDefaultRules.userIdPlaceholder).encoded(), as: UTF8.self)
        let quotedUser = String(decoding: JSONValue.string(user.rawValue).encoded(), as: UTF8.self)
        return Self.decode(Array(json.replacing(quotedPlaceholder, with: quotedUser).utf8), kind: kind)
    }

    /// The definition decoded as a rule of `kind` with the placeholder left in place, for reading the parts
    /// that never mention the user (actions, rule ID).
    package func definition(kind: PushRuleKind) -> Decoded<PushRuleDefinition> {
        Self.decode(Array(json.utf8), kind: kind)
    }

    /// Decodes rule bytes; bytes that do not parse are a malformed rule.
    private static func decode(_ bytes: [UInt8], kind: PushRuleKind) -> Decoded<PushRuleDefinition> {
        do {
            return PushRuleDefinition.decode(try JSONDocument.parse(bytes).root, kind: kind)
        } catch {
            return .malformed(RawJSON(bytes: bytes), JSONDecodingError(.constraint(JSONConstraintViolation(rule: "push.specDefault.unparsable"))))
        }
    }
}
