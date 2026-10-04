internal import FabricJSON
internal import FabricWork

/// Push rules: enable, disable, set actions, add and delete through the per-rule endpoints; ordering via
/// `before`/`after`; the read-back checks placement (DC 13.3). The document object is the global ruleset,
/// whose arrays per kind hold the rules in priority order.
struct PushRuleRule: DocumentRule {
    /// The rule.
    let target: PushRuleTarget
    /// The patch.
    let patch: PushRulePatch

    /// The rule shows the patch's state (and, for an added rule, its body and place).
    func isApplied(in document: LatestDocument) -> Bool {
        guard case .present(let rules) = kindRules(in: document) else {
            return false
        }
        let rule = rules.first(where: isTarget).flatMap(Self.object(of:))
        switch (patch, rule) {
        case (.setEnabled(let state), .some(let rule)):
            return rule["enabled"] == .bool(state.flag)
        case (.setActions(let actions), .some(let rule)):
            return JSONValue.array(actions).isSameValue(as: rule["actions"])
        case (.add(let body, let placement), .some(let rule)):
            return JSONValue.array(body.actions).isSameValue(as: rule["actions"])
                && (body.conditions.map { JSONValue.array($0).isSameValue(as: rule["conditions"]) } ?? true)
                && (body.pattern.map { rule["pattern"] == .string($0) } ?? true) && isPlaced(placement, in: rules)
        case (.delete, .some):
            return false
        case (.delete, .none):
            return true
        case (.setEnabled, .none), (.setActions, .none), (.add, .none):
            return false
        }
    }

    /// The ruleset with the patch applied, as the server will hold it.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let rules: [JSONValue]
        switch kindRules(in: document) {
        case .present(let values): rules = values
        case .absent: rules = []
        case .undecodable: return .entryUndecodable
        }
        let index = rules.firstIndex(where: isTarget)
        let existing = index.flatMap { Self.object(of: rules[$0]) }
        switch (patch, existing) {
        case (.setEnabled(let state), .some(let rule)):
            return replacing(rule.setting("enabled", .bool(state.flag)), in: rules, document: document)
        case (.setActions(let actions), .some(let rule)):
            return replacing(rule.setting("actions", .array(actions)), in: rules, document: document)
        case (.setEnabled, .none), (.setActions, .none):
            return .preconditionFailed
        case (.add(let body, let placement), _):
            return adding(body, placement, over: existing, in: rules, document: document)
        case (.delete, .some):
            return .changed(document.object.setting(kindKey, .array(rules.filter { !isTarget($0) })))
        case (.delete, .none):
            return .unchanged
        }
    }

    /// The per-rule request.
    func write(for changed: JSONObject) -> SharedDocumentWrite {
        switch patch {
        case .setEnabled(let state): .pushRule(.setEnabled(state))
        case .setActions(let actions): .pushRule(.setActions(actions))
        case .add(let body, let placement): .pushRule(.put(body, placement))
        case .delete: .pushRule(.delete)
        }
    }

    /// The ruleset with `rule` in place of the target.
    private func replacing(_ rule: JSONObject, in rules: [JSONValue], document: LatestDocument) -> ContentChange {
        .changed(document.object.setting(kindKey, .array(rules.map { isTarget($0) ? .object(rule) : $0 })))
    }

    /// The ruleset with the rule (re)placed as asked; an anchor that does not exist fails the precondition.
    private func adding(
        _ body: PushRuleBody, _ placement: PushRulePlacement, over existing: JSONObject?, in rules: [JSONValue], document: LatestDocument
    ) -> ContentChange {
        let base =
            existing
            ?? JSONObject(members: [
                JSONObject.Member(key: "rule_id", value: .string(target.rule.rawValue)), JSONObject.Member(key: "default", value: false),
                JSONObject.Member(key: "enabled", value: true),
            ])
        let rule = base.setting("actions", .array(body.actions)).setting("conditions", body.conditions.map(JSONValue.array))
            .setting("pattern", body.pattern.map(JSONValue.string))
        let others = rules.filter { !isTarget($0) }
        let position: Int
        switch placement {
        case .unspecified:
            position = others.startIndex
        case .before(let anchor):
            guard let index = others.firstIndex(where: { Self.isRule($0, named: anchor.rawValue) }) else {
                return .preconditionFailed
            }
            position = index
        case .after(let anchor):
            guard let index = others.firstIndex(where: { Self.isRule($0, named: anchor.rawValue) }) else {
                return .preconditionFailed
            }
            position = others.index(after: index)
        }
        let placed = Array(others[..<position]) + [JSONValue.object(rule)] + Array(others[position...])
        return .changed(document.object.setting(kindKey, .array(placed)))
    }

    /// Whether the target sits where `placement` asks.
    private func isPlaced(_ placement: PushRulePlacement, in rules: [JSONValue]) -> Bool {
        guard let own = rules.firstIndex(where: isTarget) else {
            return false
        }
        switch placement {
        case .unspecified:
            return true
        case .before(let anchor):
            return rules.firstIndex(where: { Self.isRule($0, named: anchor.rawValue) }).map { own < $0 } ?? false
        case .after(let anchor):
            return rules.firstIndex(where: { Self.isRule($0, named: anchor.rawValue) }).map { own > $0 } ?? false
        }
    }

    /// The rules of the target's kind.
    private func kindRules(in document: LatestDocument) -> MemberShape<[JSONValue]> {
        document.object.arrayMember(kindKey)
    }

    /// Whether an array element is the target rule.
    private func isTarget(_ value: JSONValue) -> Bool {
        Self.isRule(value, named: target.rule.rawValue)
    }

    /// The kind's member name.
    private var kindKey: JSONKey {
        JSONKey(target.kind.rawValue)
    }

    /// Whether an array element is the rule whose `rule_id` is `id`, byte for byte.
    private static func isRule(_ value: JSONValue, named id: String) -> Bool {
        guard case .object(let rule) = value, case .present(let ruleID) = rule.stringMember("rule_id") else {
            return false
        }
        return ruleID.utf8.elementsEqual(id.utf8)
    }

    /// An element as an object.
    private static func object(of value: JSONValue) -> JSONObject? {
        guard case .object(let object) = value else {
            return nil
        }
        return object
    }
}
