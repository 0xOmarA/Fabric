package import FabricJSON
package import FabricProtocol

/// An element of the content list of GetPushRulesResponseGlobal.
package struct PushRuleEntry: JSONCodable, Equatable {
    /// The actions to perform when this rule is matched.
    package let actions: [PushAction]

    /// Whether this is a default rule, or has been set explicitly.
    package let `default`: Bool

    /// Whether the push rule is enabled or not.
    package let enabled: Bool

    /// The ID of this rule.
    package let ruleId: String

    /// The conditions that must hold true for an event in order for a rule to be applied to an event. A rule
    /// with no conditions always matches. Only applicable to underride and override rules.
    package let conditions: [PushConditionEntry]?

    /// The glob-style pattern to match against. Only applicable to content rules.
    package let pattern: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        actions: [PushAction],
        `default`: Bool,
        enabled: Bool,
        ruleId: String,
        conditions: [PushConditionEntry]? = nil,
        pattern: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.actions = actions
        self.`default` = `default`
        self.enabled = enabled
        self.ruleId = ruleId
        self.conditions = conditions
        self.pattern = pattern
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        actions = try json.decode([PushAction].self, at: "actions")
        `default` = try json.decode(Bool.self, at: "default")
        enabled = try json.decode(Bool.self, at: "enabled")
        ruleId = try json.decode(String.self, at: "rule_id")
        conditions = try json.decodeOptional([PushConditionEntry].self, at: "conditions")
        pattern = try json.decodeOptional(String.self, at: "pattern")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "actions", value: actions.jsonValue()),
                JSONObject.Member(key: "default", value: `default`.jsonValue()),
                JSONObject.Member(key: "enabled", value: enabled.jsonValue()),
                JSONObject.Member(key: "rule_id", value: ruleId.jsonValue()),
                conditions.map { JSONObject.Member(key: "conditions", value: $0.jsonValue()) },
                pattern.map { JSONObject.Member(key: "pattern", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["actions", "default", "enabled", "rule_id", "conditions", "pattern"]
}
