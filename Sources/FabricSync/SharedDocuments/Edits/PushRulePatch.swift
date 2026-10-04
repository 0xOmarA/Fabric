package import FabricJSON
package import FabricWork

/// One push rule of the user's global ruleset, the document of the per-rule endpoints
/// (`/pushrules/global/{kind}/{ruleId}`, DC 13.1).
package struct PushRuleTarget: Sendable, Hashable, JSONCodable {
    /// The rule's kind.
    package let kind: SharedDocumentKey.RuleKind
    /// The rule's identifier.
    package let rule: SharedDocumentKey.RuleID

    /// A target from its parts.
    package init(kind: SharedDocumentKey.RuleKind, rule: SharedDocumentKey.RuleID) {
        self.kind = kind
        self.rule = rule
    }

    /// Decodes `[kind, ruleId]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard parts.count == 2, let kind = SharedDocumentKey.RuleKind(rawValue: try parts[0].string()) else {
            throw TaggedJSON.violation("pushRuleTarget")
        }
        self.init(kind: kind, rule: SharedDocumentKey.RuleID(try parts[1].string()))
    }

    /// Encodes `[kind, ruleId]`.
    package func jsonValue() -> JSONValue {
        [.string(kind.rawValue), .string(rule.rawValue)]
    }
}

/// An edit of one push rule (DC 13.3): each operation is one request of the per-rule endpoints; ordering
/// goes through the `before`/`after` query parameters and the read-back checks placement.
package enum PushRulePatch: Sendable, Hashable, JSONCodable {
    /// `PUT .../enabled`; a rule that does not exist fails the precondition.
    case setEnabled(PushRuleState)
    /// `PUT .../actions`; a rule that does not exist fails the precondition.
    case setActions([JSONValue])
    /// `PUT` the rule, placed as asked; a placement anchor that does not exist fails the precondition.
    case add(PushRuleBody, PushRulePlacement)
    /// `DELETE` the rule.
    case delete

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "pushRulePatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("setEnabled", 1):
            guard let state = PushRuleState(rawValue: try tagged.parts[0].string()) else {
                throw tagged.unknown()
            }
            self = .setEnabled(state)
        case ("setActions", 1):
            self = .setActions(try tagged.parts[0].elements().map { view throws(JSONDecodingError) in try view.value() })
        case ("add", 2):
            self = .add(try PushRuleBody(json: tagged.parts[0]), try PushRulePlacement(json: tagged.parts[1]))
        case ("delete", 0):
            self = .delete
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .setEnabled(let state): ["setEnabled", .string(state.rawValue)]
        case .setActions(let actions): ["setActions", .array(actions)]
        case .add(let body, let placement): ["add", body.jsonValue(), placement.jsonValue()]
        case .delete: ["delete"]
        }
    }
}

/// Whether a push rule is enabled.
package enum PushRuleState: String, Sendable, Hashable {
    /// `enabled: true`.
    case enabled
    /// `enabled: false`.
    case disabled

    /// The boolean written.
    var flag: Bool {
        switch self {
        case .enabled: true
        case .disabled: false
        }
    }
}

/// The body of a user-defined push rule (`PUT /pushrules/global/{kind}/{ruleId}`): actions, plus the
/// conditions of override and underride rules or the pattern of content rules, kept as JSON so unknown
/// actions and condition kinds survive.
package struct PushRuleBody: Sendable, Hashable, JSONCodable {
    /// The actions.
    package let actions: [JSONValue]
    /// The conditions, absent for room, sender and content rules.
    package let conditions: [JSONValue]?
    /// The glob of a content rule.
    package let pattern: String?

    /// A body from its parts.
    package init(actions: [JSONValue], conditions: [JSONValue]?, pattern: String?) {
        self.actions = actions
        self.conditions = conditions
        self.pattern = pattern
    }

    /// Decodes `{actions, conditions?, pattern?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        actions = try json.member("actions").elements().map { view throws(JSONDecodingError) in try view.value() }
        conditions = try json["conditions"].map { view throws(JSONDecodingError) in
            try view.elements().map { element throws(JSONDecodingError) in try element.value() }
        }
        pattern = try json["pattern"].map { view throws(JSONDecodingError) in try view.string() }
    }

    /// Encodes `{actions, conditions?, pattern?}`, the request body of the rule's `PUT`.
    package func jsonValue() -> JSONValue {
        .object(requestObject)
    }

    /// The request body as an object.
    var requestObject: JSONObject {
        JSONObject(
            members: [
                JSONObject.Member(key: "actions", value: .array(actions)),
                conditions.map { JSONObject.Member(key: "conditions", value: .array($0)) },
                pattern.map { JSONObject.Member(key: "pattern", value: .string($0)) },
            ].compactMap { $0 })
    }
}

/// Where a new push rule goes among the user-defined rules of its kind.
package enum PushRulePlacement: Sendable, Hashable, JSONCodable {
    /// Wherever the server puts it (the highest priority of its kind).
    case unspecified
    /// Right before the named rule (`before` query parameter).
    case before(SharedDocumentKey.RuleID)
    /// Right after the named rule (`after` query parameter).
    case after(SharedDocumentKey.RuleID)

    /// Decodes `["unspecified"]`, `["before", id]` or `["after", id]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "pushRulePlacement")
        switch (tagged.tag, tagged.parts.count) {
        case ("unspecified", 0): self = .unspecified
        case ("before", 1): self = .before(SharedDocumentKey.RuleID(try tagged.parts[0].string()))
        case ("after", 1): self = .after(SharedDocumentKey.RuleID(try tagged.parts[0].string()))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .unspecified: ["unspecified"]
        case .before(let rule): ["before", .string(rule.rawValue)]
        case .after(let rule): ["after", .string(rule.rawValue)]
        }
    }
}
