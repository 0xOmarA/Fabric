package import FabricCore
package import FabricJSON
package import FabricProtocol

/// The user's push rules decoded rule by rule from `m.push_rules` (PN 1.6.1).
///
/// Built from the wire model `PushRulesetDefinition` by `init(_:ownUserId:)`: one malformed rule is skipped
/// and logged once per process, never hiding the others (N11); predefined rule IDs the server's set lacks
/// are filled from the generated v1.19 defaults for Fabric's own evaluation (`SpecDefaultRules`), never
/// written back; rule kinds this build does not define stay verbatim in `unevaluatedKinds`.
///
/// ```swift
/// let rules = try PushRuleset(PushRulesetDefinition.global(of: content), ownUserId: account)
/// let decision = PushEvaluator().evaluate(event, rules: rules, context: context)
/// ```
package struct PushRuleset: Sendable, Equatable {
    /// `override` rules in server order; `.m.rule.master` is evaluated first wherever it appears.
    package let override: [PushRule]
    /// `content` rules.
    package let content: [PushRule]
    /// `room` rules (rule ID is the room ID).
    package let room: [PushRule]
    /// `sender` rules (rule ID is the user ID).
    package let sender: [PushRule]
    /// `underride` rules.
    package let underride: [PushRule]
    /// Kinds this build does not evaluate (for example `postcontent`), kept verbatim for round trips: each
    /// is a one-member object of the kind's name and its rules.
    package let unevaluatedKinds: [RawJSON]
    /// Every rule in spec priority order: `.m.rule.master` first, then override, content, room, sender and
    /// underride (PN 1.6.2 "Order"); computed once so evaluating an event allocates nothing.
    package let evaluationOrder: [PushRule]

    /// A ruleset of the given rules, used as given (no defaults filled).
    package init(
        override: [PushRule], content: [PushRule], room: [PushRule], sender: [PushRule], underride: [PushRule],
        unevaluatedKinds: [RawJSON] = []
    ) {
        self.override = override
        self.content = content
        self.room = room
        self.sender = sender
        self.underride = underride
        self.unevaluatedKinds = unevaluatedKinds
        let isMaster: (PushRule) -> Bool = { $0.ruleId.rawValue.utf8.elementsEqual(PredefinedRuleIds.master.utf8) }
        evaluationOrder = override.filter(isMaster) + override.filter { !isMaster($0) } + content + room + sender + underride
    }

    /// The ruleset of a decoded `global` object for the account `ownUserId`: valid rules in server order,
    /// malformed ones skipped, missing predefined rules filled from the spec defaults.
    package init(_ definition: PushRulesetDefinition, ownUserId: UserId) {
        self.init(serverRules: definition.rules(of:), unknownKinds: definition.unknownKinds, ownUserId: ownUserId)
    }

    /// The spec's predefined rules alone, for an account whose `m.push_rules` has not arrived or does not
    /// decode.
    package static func specDefaults(for ownUserId: UserId) -> PushRuleset {
        PushRuleset(serverRules: { _ in [] }, unknownKinds: JSONObject(), ownUserId: ownUserId)
    }

    /// The ruleset of the server's decoded rules per kind, with the spec defaults filled in.
    private init(serverRules: (PushRuleKind) -> [Decoded<PushRuleDefinition>], unknownKinds: JSONObject, ownUserId: UserId) {
        func rules(_ kind: PushRuleKind) -> [PushRule] {
            RulesetAssembly.rules(of: kind, server: serverRules(kind), ownUserId: ownUserId)
        }
        self.init(
            override: rules(.override), content: rules(.content), room: rules(.room), sender: rules(.sender), underride: rules(.underride),
            unevaluatedKinds: unknownKinds.members.map { member in
                RuleDiagnostics.reportOnce(.unevaluatedKind(member.key.rawValue))
                return RawJSON(bytes: JSONValue.object(JSONObject(members: [member])).encoded())
            })
        RulesetAssembly.reportDivergentDefaults(in: self)
    }

    /// The predefined rules whose actions differ from the spec's v1.19 definition; they are used as the
    /// server sends them (PN 1.6.2 "Defaults", N11).
    package func divergencesFromSpecDefaults() -> [PushRuleId] {
        [(kind: PushRuleKind.override, rules: override), (kind: .underride, rules: underride)].flatMap { entry in
            entry.rules.filter { rule in
                RulesetAssembly.specActions(of: rule.ruleId, kind: entry.kind).map { $0 != rule.actions } ?? false
            }.map(\.ruleId)
        }
    }
}

/// Rule IDs the evaluator treats specially.
enum PredefinedRuleIds {
    /// `.m.rule.master`, evaluated before every other rule.
    static let master = ".m.rule.master"
}

/// The steps that turn the server's decoded rules of one kind into the evaluator's.
private enum RulesetAssembly {
    /// The valid server rules of `kind` in order, with the spec defaults the server lacks inserted.
    static func rules(of kind: PushRuleKind, server: [Decoded<PushRuleDefinition>], ownUserId: UserId) -> [PushRule] {
        let present = server.compactMap { decoded in ruleId(of: decoded) }
        let defaults = SpecDefaultRules.definitions(of: kind, for: ownUserId)
        let missing = defaults.filter { decoded in
            switch decoded {
            case .valid(let rule, _): !present.contains { $0.utf8.elementsEqual(rule.ruleId.rawValue.utf8) }
            case .unrecognized, .malformed: false
            }
        }
        let merged = missing.reduce(server) { merged, fill in
            insert(fill, into: merged, specOrder: defaults)
        }
        return merged.compactMap { decoded in usable(decoded, kind: kind) }
    }

    /// The rule a decoded definition becomes, or `nil` (logged once) when it or a condition is malformed.
    private static func usable(_ decoded: Decoded<PushRuleDefinition>, kind: PushRuleKind) -> PushRule? {
        switch decoded {
        case .valid(let definition, _):
            let rule = PushRule(definition, kind: kind)
            let hasMalformedCondition = rule.conditions.contains { condition in
                switch condition {
                case .malformed: true
                case .eventMatch, .eventPropertyIs, .eventPropertyContains, .containsDisplayName, .roomMemberCount,
                    .senderNotificationPermission, .unknown:
                    false
                }
            }
            if hasMalformedCondition {
                RuleDiagnostics.reportOnce(.malformedRule(kind: kind.rawValue, ruleId: rule.ruleId.rawValue))
            }
            return rule
        case .unrecognized(let raw), .malformed(let raw, _):
            let problem: RuleProblem =
                ruleId(in: raw).map { .malformedRule(kind: kind.rawValue, ruleId: $0) }
                ?? .unidentifiedRule(kind: kind.rawValue, byteCount: raw.bytes.count)
            RuleDiagnostics.reportOnce(problem)
            return nil
        }
    }

    /// Inserts the spec default `fill` next to its spec neighbours: after the nearest earlier predefined rule
    /// present, else before the nearest later one, else at the end, where server-default rules belong
    /// (below user-defined rules, spec "Predefined Rules").
    private static func insert(
        _ fill: Decoded<PushRuleDefinition>, into rules: [Decoded<PushRuleDefinition>], specOrder: [Decoded<PushRuleDefinition>]
    ) -> [Decoded<PushRuleDefinition>] {
        let specIds = specOrder.compactMap { ruleId(of: $0) }
        let rank: (Decoded<PushRuleDefinition>) -> Int? = { decoded in
            ruleId(of: decoded).flatMap { id in specIds.firstIndex { $0.utf8.elementsEqual(id.utf8) } }
        }
        guard let fillRank = rank(fill) else {
            return rules + [fill]
        }
        if let after = rules.lastIndex(where: { rank($0).map { $0 < fillRank } ?? false }) {
            return Array(rules[...after]) + [fill] + Array(rules[rules.index(after: after)...])
        }
        if let before = rules.firstIndex(where: { rank($0).map { $0 > fillRank } ?? false }) {
            return Array(rules[..<before]) + [fill] + Array(rules[before...])
        }
        return rules + [fill]
    }

    /// The rule ID of a decoded rule, read from its bytes when it did not decode.
    private static func ruleId(of decoded: Decoded<PushRuleDefinition>) -> String? {
        switch decoded {
        case .valid(let rule, _): rule.ruleId.rawValue
        case .unrecognized(let raw), .malformed(let raw, _): ruleId(in: raw)
        }
    }

    /// The `rule_id` string of a rule object's bytes, if readable.
    private static func ruleId(in raw: RawJSON) -> String? {
        (try? raw.document().root).flatMap { root in try? root.decode(String.self, at: "rule_id") }
    }

    /// The spec's actions for a predefined rule ID of `kind`, or `nil` when the ID is not predefined.
    static func specActions(of ruleId: PushRuleId, kind: PushRuleKind) -> PushActions? {
        SpecDefaultRules.texts(of: kind).first { $0.ruleId.utf8.elementsEqual(ruleId.rawValue.utf8) }.flatMap { text in
            switch text.definition(kind: kind) {
            case .valid(let definition, _): PushActions(definition.actions)
            case .unrecognized, .malformed: nil
            }
        }
    }

    /// Logs each predefined rule whose actions differ from the spec, once per process.
    static func reportDivergentDefaults(in ruleset: PushRuleset) {
        for ruleId in ruleset.divergencesFromSpecDefaults() {
            RuleDiagnostics.reportOnce(.divergentDefault(ruleId: ruleId.rawValue))
        }
    }
}
