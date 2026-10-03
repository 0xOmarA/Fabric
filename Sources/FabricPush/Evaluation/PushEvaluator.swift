internal import FabricCore

/// The pure, total evaluator shared by every process and by DC's counts (PN 1.6.2).
///
/// Rules are scanned in spec priority order and the first rule whose conditions all hold decides. Each
/// condition is three-valued (`ConditionOutcome`): a rule with any `noMatch` does not match, a rule whose
/// conditions all `match` matches, and a rule left with `unknown` conditions can be decided only with more
/// context. Such a rule before the deciding one makes the decision `undetermined`, carrying every missing
/// need and the provisional decision of treating unknowns as matches. Malformed rules, unknown condition
/// kinds and disabled rules never match, and nothing aborts the scan.
///
/// Ignored senders are applied by `Notability.classify`, which is how counts and the ledger evaluate
/// (PN 1.6.3); this function needs only the rules and the context.
///
/// ```swift
/// switch PushEvaluator().evaluate(event, rules: rules, context: context) {
/// case .notify(let presentation): ...
/// case .silent: ...
/// case .undetermined(let missing, _): try source.enqueueStateFetch(room: event.room, needs: missing)
/// }
/// ```
package struct PushEvaluator: Sendable {
    /// An evaluator; it holds no state.
    package init() {}

    /// Evaluates `event` (decrypted clear event when available, otherwise the `m.room.encrypted` envelope)
    /// against `rules` in spec priority order.
    package func evaluate(_ event: PushableEvent, rules: PushRuleset, context: PushEvaluationContext) -> PushDecision {
        guard event.sender != context.ownUserId else {
            return .silent(.ownEvent)
        }
        var scan = ScanState.decidable
        for rule in rules.evaluationOrder {
            switch RuleEvaluation.outcome(of: rule, for: event, context: context) {
            case .match:
                return scan.decision(matched: ProvisionalDecision(matched: rule))
            case .noMatch:
                continue
            case .unknown(let needs):
                scan.record(needs, rule: rule)
            }
        }
        return scan.decision(matched: .silent(.noRuleMatched))
    }
}

/// What the scan has seen before the deciding rule.
private enum ScanState {
    /// Every earlier rule was decided as not matching.
    case decidable
    /// Some earlier rule needs context; the first such rule gives the provisional decision.
    case pending(missing: Set<ContextNeed>, provisional: ProvisionalDecision)

    /// Notes a rule whose outcome depends on `needs`.
    mutating func record(_ needs: Set<ContextNeed>, rule: PushRule) {
        switch self {
        case .decidable: self = .pending(missing: needs, provisional: ProvisionalDecision(matched: rule))
        case .pending(let missing, let provisional): self = .pending(missing: missing.union(needs), provisional: provisional)
        }
    }

    /// The decision when `matched` is the first rule that definitely matches (or no rule matched).
    func decision(matched: ProvisionalDecision) -> PushDecision {
        switch self {
        case .decidable: matched.decision
        case .pending(let missing, let provisional): .undetermined(missing: missing, provisional: provisional)
        }
    }
}
