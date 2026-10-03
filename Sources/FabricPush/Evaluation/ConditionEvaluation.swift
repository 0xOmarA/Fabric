internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// The three-valued result of a condition or a rule (PN 1.6.2 "Three values").
enum ConditionOutcome: Equatable {
    /// Holds.
    case match
    /// Does not hold.
    case noMatch
    /// Cannot be decided without this context.
    case unknown(Set<ContextNeed>)
}

/// Evaluation of one rule and its conditions against an event.
enum RuleEvaluation {
    /// The rule's outcome: disabled rules and rules with a malformed condition never match; otherwise any
    /// `noMatch` decides, then any `unknown`, else `match` (an empty condition list matches).
    static func outcome(of rule: PushRule, for event: PushableEvent, context: PushEvaluationContext) -> ConditionOutcome {
        switch rule.enablement {
        case .disabled: return .noMatch
        case .enabled: break
        }
        guard !rule.conditions.contains(where: isMalformed) else {
            return .noMatch
        }
        var missing: Set<ContextNeed> = []
        for condition in rule.conditions {
            switch outcome(of: condition, for: event, context: context) {
            case .match: continue
            case .noMatch: return .noMatch
            case .unknown(let needs): missing.formUnion(needs)
            }
        }
        return missing.isEmpty ? .match : .unknown(missing)
    }

    /// The outcome of one condition.
    static func outcome(of condition: PushCondition, for event: PushableEvent, context: PushEvaluationContext) -> ConditionOutcome {
        switch condition {
        case .eventMatch(let key, let pattern):
            return matches(event.property(at: key), pattern: pattern, mode: key.isContentBody ? .wordBounded : .wholeValue)
        case .eventPropertyIs(let key, let value):
            return scalar(of: event.property(at: key)).map { $0 == value ? .match : .noMatch } ?? .noMatch
        case .eventPropertyContains(let key, let value):
            return contains(event.property(at: key), value)
        case .containsDisplayName:
            return DisplayNameCondition.outcome(body: event.property(at: DottedPath("content.body")), displayName: context.ownDisplayName)
        case .roomMemberCount(let predicate):
            switch context.joinedMemberCount {
            case .known(let count): return predicate.holds(for: Int64(count)) ? .match : .noMatch
            case .confirmedAbsent, .unknown, .unavailable: return .unknown([.memberCount])
            }
        case .senderNotificationPermission(let key):
            return permission(for: key, context: context)
        case .unknown, .malformed:
            return .noMatch
        }
    }

    /// Whether a condition makes its rule malformed.
    private static func isMalformed(_ condition: PushCondition) -> Bool {
        switch condition {
        case .malformed: true
        case .eventMatch, .eventPropertyIs, .eventPropertyContains, .containsDisplayName, .roomMemberCount, .senderNotificationPermission,
            .unknown:
            false
        }
    }

    /// `event_match`: only a string value can match, even for the pattern `*` (spec).
    private static func matches(_ property: EventProperty, pattern: GlobPattern, mode: GlobMatchMode) -> ConditionOutcome {
        let text: String? =
            switch property {
            case .value(let view): try? view.string()
            case .identifier(let identifier): identifier
            case .absent: nil
            }
        return text.map { pattern.matches($0, mode: mode) ? .match : .noMatch } ?? .noMatch
    }

    /// The canonical scalar a property holds: strings, integers within ±(2^53 − 1), booleans and null;
    /// anything else (floats, out-of-range integers, containers) is not a scalar and matches nothing.
    private static func scalar(of property: EventProperty) -> ScalarJSON? {
        switch property {
        case .value(let view): try? ScalarJSON(json: view)
        case .identifier(let identifier): .string(identifier)
        case .absent: nil
        }
    }

    /// `event_property_contains`: the property must be an array; elements that are not scalars are ignored.
    private static func contains(_ property: EventProperty, _ value: ScalarJSON) -> ConditionOutcome {
        switch property {
        case .value(let view) where view.kind == .array:
            let elements = (try? view.elements()) ?? []
            return elements.contains { (try? ScalarJSON(json: $0)) == value } ? .match : .noMatch
        case .value, .identifier, .absent:
            return .noMatch
        }
    }

    /// `sender_notification_permission`: a key without a level is permitted to no one, whatever the sender's
    /// power; otherwise both the sender's power and the levels must be known.
    private static func permission(for key: NotificationPowerKey, context: PushEvaluationContext) -> ConditionOutcome {
        switch (context.notificationPowers, context.senderPower) {
        case (.known(let powers), .known(let power)):
            return powers.requiredLevel(for: key).map { power.satisfies($0) ? .match : .noMatch } ?? .noMatch
        case (.known(let powers), .confirmedAbsent), (.known(let powers), .unknown), (.known(let powers), .unavailable):
            return powers.requiredLevel(for: key) == nil ? .noMatch : .unknown([.powerLevels])
        case (.confirmedAbsent, _), (.unknown, _), (.unavailable, _):
            return .unknown([.powerLevels])
        }
    }
}
