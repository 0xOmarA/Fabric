package import FabricCore
package import FabricJSON
package import FabricProtocol
internal import FabricSync

/// A moderation policy rule as the timeline of a policy room shows it, as a state tile (`moderation_policies.md`,
/// ES 3.2): which kind of entity the rule is about, the glob that names the entities, what the list recommends and
/// why.
///
/// The module describes data structures only and leaves their interpretation to whoever subscribes, so a tile
/// reports what the rule says and enforces nothing. A rule whose content has no entity is a rule that was removed:
/// servers and bots remove a rule by sending the same state key with empty content.
///
/// ```swift
/// switch ModerationPolicyTile.of(.user, content: view) {
/// case .rule(let tile): show(tile)
/// case .removed: showRemoval()
/// }
/// ```
nonisolated package struct ModerationPolicyTile: Sendable, Equatable {
    /// What kind of entity the rule is about.
    package let target: PolicyRuleTarget
    /// The glob that names the entities, as written (a user ID, a server name or a room ID or alias pattern).
    package let entity: UserText
    /// What the list recommends.
    package let recommendation: PolicyAction
    /// Why, in the list owner's words, when they gave a reason.
    package let reason: UserText?

    /// A tile from its parts.
    package init(target: PolicyRuleTarget, entity: UserText, recommendation: PolicyAction, reason: UserText?) {
        self.target = target
        self.entity = entity
        self.recommendation = recommendation
        self.reason = reason
    }

    /// What a rule event's `content` stands for.
    package static func of(_ target: PolicyRuleTarget, content: JSONView) -> ModerationPolicyOutcome {
        of(target, rule: try? PolicyRuleContent(json: content))
    }

    /// What a decoded rule stands for; no rule, or one without an entity, is a removed rule.
    package static func of(_ target: PolicyRuleTarget, rule: PolicyRuleContent?) -> ModerationPolicyOutcome {
        guard let rule, !rule.entity.isEmpty else {
            return .removed
        }
        return .rule(
            ModerationPolicyTile(
                target: target, entity: UserText(rule.entity), recommendation: PolicyAction(rule.recommendation),
                reason: rule.reason.flatMap { $0.isEmpty ? nil : UserText($0) }))
    }

    /// Whether the rule's entity pattern matches `identifier` (a user ID, a server name, a room ID or an alias),
    /// as the specification's glob matching reads it.
    package func matches(_ identifier: String) -> Bool {
        GlobPattern.matches(entity.revealForDisplay(), identifier)
    }
}

/// What a policy rule event stands for.
nonisolated package enum ModerationPolicyOutcome: Sendable, Equatable {
    /// A rule that is in force.
    case rule(ModerationPolicyTile)
    /// A rule that was removed: the event's content names no entity.
    case removed
}

/// What a policy list recommends about an entity.
nonisolated package enum PolicyAction: Sendable, Hashable {
    /// `m.ban`: the entity should be banned from participation where possible.
    case ban
    /// `m.takedown`: the entity's content should be removed.
    case takedown
    /// A recommendation this build does not know, as written.
    case other(String)

    /// The action a recommendation states.
    init(_ recommendation: PolicyRecommendation) {
        switch recommendation {
        case .ban: self = .ban
        case .takedown: self = .takedown
        case .unknown(let text): self = .other(text)
        }
    }
}
