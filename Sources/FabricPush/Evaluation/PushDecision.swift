package import FabricProtocol

/// Result of evaluating one event (PN 1.6.2).
package enum PushDecision: Sendable, Equatable {
    /// A rule matched and notifies.
    case notify(NotifyPresentation)
    /// A rule matched without `notify`, or no rule matched.
    case silent(SilentCause)
    /// A higher-priority rule could not be decided because context is missing; `provisional` is the
    /// decision obtained by treating unknown conditions as matching (used only after the context grace of
    /// PN 1.7.6).
    case undetermined(missing: Set<ContextNeed>, provisional: ProvisionalDecision)
}

/// How a notifying event is presented.
package struct NotifyPresentation: Sendable, Equatable {
    /// The matched rule.
    package let rule: PushRuleId
    /// Its sound tweak.
    package let sound: SoundTweak
    /// Its highlight tweak.
    package let highlight: HighlightTweak

    /// A presentation of the given parts.
    package init(rule: PushRuleId, sound: SoundTweak, highlight: HighlightTweak) {
        self.rule = rule
        self.sound = sound
        self.highlight = highlight
    }
}

/// Why an event is silent.
package enum SilentCause: Sendable, Equatable {
    /// This rule matched without `notify` (mute, suppress_notices, member events, reactions, edits).
    case rule(PushRuleId)
    /// No rule matched.
    case noRuleMatched
    /// The sender is the user (never evaluated further).
    case ownEvent
    /// The sender is in `m.ignored_user_list`.
    case ignoredSender
}

/// The decision used when context stays missing past the grace (unknown conditions as matches).
package enum ProvisionalDecision: Sendable, Equatable {
    /// Notifies with this presentation.
    case notify(NotifyPresentation)
    /// Silent.
    case silent(SilentCause)
}

/// The decision a matched rule makes.
extension ProvisionalDecision {
    /// `notify` with the rule's tweaks when its actions notify, otherwise silent by this rule.
    init(matched rule: PushRule) {
        switch rule.actions.notify {
        case .notify: self = .notify(NotifyPresentation(rule: rule.ruleId, sound: rule.actions.sound, highlight: rule.actions.highlight))
        case .silent: self = .silent(.rule(rule.ruleId))
        }
    }

    /// The same decision as a final one.
    var decision: PushDecision {
        switch self {
        case .notify(let presentation): .notify(presentation)
        case .silent(let cause): .silent(cause)
        }
    }
}
