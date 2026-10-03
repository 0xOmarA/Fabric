package import FabricCore
package import FabricProtocol

/// Whether any event of a room could notify under the current rules (PN 1.6.2), used to skip fetching gaps
/// whose events cannot notify (attack R1-P4).
package enum RoomNotifiability: Sendable, Equatable {
    /// Some event could match a notifying rule.
    case possible
    /// No event can notify: `.m.rule.master` is enabled, or an enabled override rule whose only condition is
    /// `event_match room_id <this room>` has no `notify` action and precedes every notifying override.
    case impossible(PushRuleId)
}

/// Reachability from the rules alone.
extension PushEvaluator {
    /// Decides reachability from the rules alone; conservative: anything uncertain is `.possible`.
    ///
    /// Overrides are walked in evaluation order (the master rule first). An enabled master rule without
    /// conditions and without `notify` matches every event first, and so does an enabled room mute: an
    /// override whose only condition is an `event_match` on `room_id` whose glob matches this room, without
    /// `notify` (`room_id` is always the room, so the rule matches every event of it). Any enabled override
    /// that could notify, seen before such a rule, could match first, so the room stays `.possible`;
    /// silent overrides of other shapes do not change that. Rules that can never match (disabled, malformed,
    /// or with an unknown condition kind) are passed over.
    package func notifiability(of room: RoomId, rules: PushRuleset) -> RoomNotifiability {
        for rule in rules.evaluationOrder.prefix(rules.override.count) {
            switch Reachability.role(of: rule, in: room) {
            case .silencesEveryEvent: return .impossible(rule.ruleId)
            case .mayNotify: return .possible
            case .neverMatches, .silentOtherwise: continue
            }
        }
        return .possible
    }
}

/// How one override rule bears on a room's reachability.
private enum OverrideRole {
    /// It matches every event of the room and does not notify.
    case silencesEveryEvent
    /// It may match some event and notifies.
    case mayNotify
    /// It cannot match any event.
    case neverMatches
    /// It may match some events, silently.
    case silentOtherwise
}

/// Classification of override rules for reachability.
private enum Reachability {
    /// The role of `rule` for events of `room`.
    static func role(of rule: PushRule, in room: RoomId) -> OverrideRole {
        switch rule.enablement {
        case .disabled: return .neverMatches
        case .enabled: break
        }
        guard rule.conditions.allSatisfy(canEverMatch) else {
            return .neverMatches
        }
        switch rule.actions.notify {
        case .notify: return .mayNotify
        case .silent: return matchesEveryEvent(rule.conditions, of: room) ? .silencesEveryEvent : .silentOtherwise
        }
    }

    /// Whether `conditions` hold for every event of `room`: none at all, or exactly one `event_match` on
    /// `room_id` whose glob matches the room ID.
    private static func matchesEveryEvent(_ conditions: [PushCondition], of room: RoomId) -> Bool {
        guard let only = conditions.first, conditions.count == 1 else {
            return conditions.isEmpty
        }
        switch only {
        case .eventMatch(let key, let pattern):
            return key.isExactly(["room_id"]) && pattern.matches(room.rawValue, mode: .wholeValue)
        case .eventPropertyIs, .eventPropertyContains, .containsDisplayName, .roomMemberCount, .senderNotificationPermission, .unknown,
            .malformed:
            return false
        }
    }

    /// Whether a condition can hold for some event: unknown kinds never match, and a malformed condition
    /// makes its rule skipped (spec, PN 1.6.2 "Unknown").
    private static func canEverMatch(_ condition: PushCondition) -> Bool {
        switch condition {
        case .unknown, .malformed: false
        case .eventMatch, .eventPropertyIs, .eventPropertyContains, .containsDisplayName, .roomMemberCount, .senderNotificationPermission:
            true
        }
    }
}
