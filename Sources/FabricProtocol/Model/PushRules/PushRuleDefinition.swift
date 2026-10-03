internal import FabricCore
package import FabricJSON

/// One push rule as the spec defines it on the wire (spec `push_rule.yaml`): the data model of the
/// `m.push_rules` account data and of the per-rule endpoints (DC 13.1 `SharedDocumentKey.pushRule`).
///
/// How a rule matches depends on its kind, so a rule is always decoded for a kind
/// (`decode(_:kind:)`): override and underride rules carry conditions, content rules a pattern, room and
/// sender rules match by their rule ID. Keys the model does not interpret stay in `extensions`, and every
/// condition keeps its exact bytes, so a rule re-encodes unchanged (backbone 8.3, DC 13.3).
package struct PushRuleDefinition: Sendable, Equatable {
    /// `rule_id`.
    package let ruleId: PushRuleId
    /// `default`.
    package let origin: RuleOrigin
    /// `enabled`.
    package let enablement: RuleEnablement
    /// What the rule matches.
    package let criteria: PushRuleCriteria
    /// `actions`, in order.
    package let actions: [PushAction]
    /// Members the model does not interpret, in order.
    package let extensions: JSONObject

    /// A rule Fabric creates.
    package init(
        ruleId: PushRuleId, origin: RuleOrigin, enablement: RuleEnablement, criteria: PushRuleCriteria, actions: [PushAction],
        extensions: JSONObject = JSONObject()
    ) {
        self.ruleId = ruleId
        self.origin = origin
        self.enablement = enablement
        self.criteria = criteria
        self.actions = actions
        self.extensions = extensions
    }

    /// Decodes one rule of `kind`, kept inert with its bytes when malformed (one bad rule never hides the
    /// others, PN 1.6.1).
    package static func decode(_ view: JSONView, kind: PushRuleKind) -> Decoded<PushRuleDefinition> {
        do {
            return .valid(try PushRuleDefinition(json: view, kind: kind), view.raw)
        } catch {
            switch error.failure {
            case .unrecognized: return .unrecognized(view.raw)
            case .missingKey, .typeMismatch, .invalidNumber, .numberOutOfRange, .depthLimitExceeded, .constraint:
                return .malformed(view.raw, error)
            }
        }
    }

    /// Decodes a rule of `kind`; a rule of an unknown kind is `unrecognized`.
    package init(json: JSONView, kind: PushRuleKind) throws(JSONDecodingError) {
        try json.requireMaterialisable()
        ruleId = try json.decode(PushRuleId.self, at: "rule_id")
        origin = try json.decode(Bool.self, at: "default") ? .serverDefault : .userDefined
        enablement = try json.decode(Bool.self, at: "enabled") ? .enabled : .disabled
        var actions: [PushAction] = []
        for (offset, element) in try json.member("actions").elementsOrThrow(at: "actions").enumerated() {
            do {
                actions.append(try PushAction(json: element))
            } catch {
                throw error.prefixed(with: .index(offset)).prefixed(with: .key("actions"))
            }
        }
        self.actions = actions
        let interpreted: Set<JSONKey>
        switch kind {
        case .override, .underride:
            if let conditions = json["conditions"] {
                criteria = .conditions(try conditions.elementsOrThrow(at: "conditions").map { Decoded<PushConditionDefinition>.decode(from: $0) })
            } else {
                criteria = .conditionsOmitted
            }
            interpreted = ["rule_id", "default", "enabled", "actions", "conditions"]
        case .content:
            criteria = .pattern(try json.decode(String.self, at: "pattern"))
            interpreted = ["rule_id", "default", "enabled", "actions", "pattern"]
        case .room, .sender:
            criteria = .ruleIdTarget
            interpreted = ["rule_id", "default", "enabled", "actions"]
        case .unknown:
            throw JSONDecodingError(.unrecognized)
        }
        extensions = try JSONObject.unmodelled(in: json, except: interpreted)
    }

    /// The rule object.
    package func jsonValue() -> JSONValue {
        var object = JSONObject([
            "rule_id": ruleId.jsonValue(),
            "default": .bool(origin == .serverDefault),
            "enabled": .bool(enablement == .enabled),
            "actions": .array(actions.map { $0.jsonValue() }),
        ])
        switch criteria {
        case .conditions(let conditions):
            object["conditions"] = .array(conditions.map(\.raw).map(JSONValue.reparsed))
        case .pattern(let pattern):
            object["pattern"] = .string(pattern)
        case .conditionsOmitted, .ruleIdTarget:
            break
        }
        for member in extensions.members {
            object[member.key] = member.value
        }
        return .object(object)
    }
}

/// What a push rule matches.
package enum PushRuleCriteria: Sendable, Equatable {
    /// Override and underride rules: every condition must hold; each keeps its bytes.
    case conditions([Decoded<PushConditionDefinition>])
    /// Override and underride rules without `conditions`: the rule always matches.
    case conditionsOmitted
    /// Content rules: a glob on `content.body`.
    case pattern(String)
    /// Room and sender rules: the rule ID is the room or the sender.
    case ruleIdTarget
}

/// The `global` ruleset of `m.push_rules` and of `GET /pushrules/` (spec `push_ruleset.yaml`).
///
/// The `m.push_rules` content type itself (W1.2's content model) keeps `global` as received; this model
/// decodes it (`global(of:)`), so both read the same bytes.
package struct PushRulesetDefinition: Sendable, Equatable {
    /// `override` rules in server order.
    package let override: [Decoded<PushRuleDefinition>]
    /// `content` rules.
    package let content: [Decoded<PushRuleDefinition>]
    /// `room` rules.
    package let room: [Decoded<PushRuleDefinition>]
    /// `sender` rules.
    package let sender: [Decoded<PushRuleDefinition>]
    /// `underride` rules.
    package let underride: [Decoded<PushRuleDefinition>]
    /// Members of kinds this spec version does not define, verbatim and in order.
    package let unknownKinds: JSONObject

    /// The ruleset under `global` in the content of an `m.push_rules` account data event.
    package static func global(of content: EventContentView) throws(JSONDecodingError) -> PushRulesetDefinition {
        try content.view.decode(PushRulesetDefinition.self, at: "global")
    }

    /// The rules of one of the five kinds; an unknown kind has none here (they are in `unknownKinds`).
    package func rules(of kind: PushRuleKind) -> [Decoded<PushRuleDefinition>] {
        switch kind {
        case .override: override
        case .content: content
        case .room: room
        case .sender: sender
        case .underride: underride
        case .unknown: []
        }
    }
}

/// Rulesets decode kind by kind and encode back with unknown kinds verbatim.
extension PushRulesetDefinition: JSONCodable {
    /// Decodes a ruleset; a kind whose value is not an array fails the ruleset, a bad rule only itself.
    package init(json: JSONView) throws(JSONDecodingError) {
        func rules(_ kind: PushRuleKind) throws(JSONDecodingError) -> [Decoded<PushRuleDefinition>] {
            let key = JSONKey(kind.rawValue)
            guard let array = json[key] else {
                return []
            }
            return try array.elementsOrThrow(at: key).map { PushRuleDefinition.decode($0, kind: kind) }
        }
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        try json.requireMaterialisable()
        override = try rules(.override)
        content = try rules(.content)
        room = try rules(.room)
        sender = try rules(.sender)
        underride = try rules(.underride)
        unknownKinds = try JSONObject.unmodelled(in: json, except: Set(PushRuleKind.evaluationOrder.map { JSONKey($0.rawValue) }))
    }

    /// The ruleset object: the five kinds in evaluation order, then unknown kinds.
    package func jsonValue() -> JSONValue {
        var object = JSONObject()
        for kind in PushRuleKind.evaluationOrder {
            object[JSONKey(kind.rawValue)] = .array(rules(of: kind).map(\.raw).map(JSONValue.reparsed))
        }
        for member in unknownKinds.members {
            object[member.key] = member.value
        }
        return .object(object)
    }
}
