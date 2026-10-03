package import FabricJSON
package import FabricProtocol

/// One push rule in the evaluator's form (PN 1.6.1): paths parsed, globs compiled, and the predefined
/// conditions of content, room and sender rules made explicit, so every kind evaluates the same way.
package struct PushRule: Sendable, Equatable {
    /// Rule ID; server-default IDs start with a dot.
    package let ruleId: PushRuleId
    /// Whether it can match.
    package let enablement: RuleEnablement
    /// The rule's conditions in order (predefined for room, sender and content kinds).
    package let conditions: [PushCondition]
    /// The rule's actions.
    package let actions: PushActions

    /// A rule with the given parts.
    package init(ruleId: PushRuleId, enablement: RuleEnablement, conditions: [PushCondition], actions: PushActions) {
        self.ruleId = ruleId
        self.enablement = enablement
        self.conditions = conditions
        self.actions = actions
    }

    /// The evaluator's form of a decoded wire rule of `kind`.
    ///
    /// A content rule becomes `event_match content.body <pattern>` (word-bounded, spec "Push Rules"); a room
    /// rule an exact `room_id` match and a sender rule an exact `sender` match on its rule ID, compared by
    /// bytes like every identifier. Override and underride rules keep their conditions; without
    /// `conditions` they always match.
    package init(_ definition: PushRuleDefinition, kind: PushRuleKind) {
        let conditions: [PushCondition] =
            switch definition.criteria {
            case .conditions(let decoded): decoded.map(PushCondition.init)
            case .conditionsOmitted: []
            case .pattern(let pattern): [.eventMatch(key: DottedPath("content.body"), pattern: GlobPattern(pattern))]
            case .ruleIdTarget: Self.targetConditions(of: definition.ruleId, kind: kind)
            }
        self.init(ruleId: definition.ruleId, enablement: definition.enablement, conditions: conditions, actions: PushActions(definition.actions))
    }

    /// The predefined condition of a room or sender rule.
    private static func targetConditions(of ruleId: PushRuleId, kind: PushRuleKind) -> [PushCondition] {
        switch kind {
        case .room: [.eventPropertyIs(key: DottedPath("room_id"), value: .string(ruleId.rawValue))]
        case .sender: [.eventPropertyIs(key: DottedPath("sender"), value: .string(ruleId.rawValue))]
        case .override, .content, .underride, .unknown: []
        }
    }
}

/// One condition; unknown and malformed ones are kept, never dropped (PN 1.6.1).
package enum PushCondition: Sendable, Equatable {
    /// `event_match` glob on a dotted path (word-boundary semantics for `content.body`).
    case eventMatch(key: DottedPath, pattern: GlobPattern)
    /// `event_property_is` exact scalar match.
    case eventPropertyIs(key: DottedPath, value: ScalarJSON)
    /// `event_property_contains` exact scalar membership in an array.
    case eventPropertyContains(key: DottedPath, value: ScalarJSON)
    /// Deprecated `contains_display_name` (still evaluated for user-defined rules).
    case containsDisplayName
    /// `room_member_count` with its comparison.
    case roomMemberCount(MemberCountPredicate)
    /// `sender_notification_permission` with the `notifications` key.
    case senderNotificationPermission(key: NotificationPowerKey)
    /// A kind this spec version does not define: never matches (spec).
    case unknown(RawJSON)
    /// A known kind with invalid parameters: the whole rule is skipped and logged once.
    case malformed(RawJSON, JSONDecodingError)

    /// The evaluator's form of one decoded wire condition.
    package init(_ decoded: Decoded<PushConditionDefinition>) {
        switch decoded {
        case .valid(.eventMatch(let key, let pattern), _):
            self = .eventMatch(key: DottedPath(key), pattern: GlobPattern(pattern))
        case .valid(.eventPropertyIs(let key, let value), _):
            self = .eventPropertyIs(key: DottedPath(key), value: value)
        case .valid(.eventPropertyContains(let key, let value), _):
            self = .eventPropertyContains(key: DottedPath(key), value: value)
        case .valid(.containsDisplayName, _):
            self = .containsDisplayName
        case .valid(.roomMemberCount(let predicate), _):
            self = .roomMemberCount(predicate)
        case .valid(.senderNotificationPermission(let key), _):
            self = .senderNotificationPermission(key: NotificationPowerKey(key))
        case .unrecognized(let raw):
            self = .unknown(raw)
        case .malformed(let raw, let error):
            self = .malformed(raw, error)
        }
    }
}

/// A key of the `notifications` object of `m.room.power_levels` (`room` is the only one the spec defines);
/// compared by bytes.
package struct NotificationPowerKey: Sendable, Hashable {
    /// The key text.
    package let rawValue: String

    /// The `room` key, the level needed for an `@room` notification.
    package static let room = NotificationPowerKey("room")

    /// Wraps a key; every string is a valid key.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// Byte equality.
    package static func == (lhs: NotificationPowerKey, rhs: NotificationPowerKey) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    /// Hashes the text, consistently with `==`.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }
}
