package import FabricCore
package import FabricJSON

/// Validation of state content before it enters the state map (DC 6.6 `writeKey`, backbone 8.2).
extension RoomVersionRules {
    /// Whether the `content` of a state event of `type` has the shape the spec requires.
    ///
    /// Invalid content still updates its state key, but readers treat the key as absent (C47), so the map
    /// never diverges from the server's keys and a redacted topic or name reads as removed (spec
    /// "Redactions"). Types this function has no rule for are `notChecked`; their consumers decode leniently.
    /// Power levels are checked against the version's value rule without the creators; the version 12
    /// creator rule is applied when they are read with `powerLevels(from:creators:)`.
    ///
    /// ```swift
    /// switch rules.validateStateContent(type: event.type, content: event.content.view) {
    /// case .valid, .notChecked: ...
    /// case .invalid(let violation): ...
    /// }
    /// ```
    package func validateStateContent(type: EventType, content: JSONView) -> StateContentValidity {
        guard content.kind == .object else {
            return .invalid(.contentNotAnObject)
        }
        guard let shape = StateContentShape.forType(type.rawValue) else {
            return .notChecked
        }
        switch shape {
        case .powerLevels:
            do {
                _ = try readPowerLevels(from: content, creatorCheck: .skipped)
                return .valid
            } catch {
                return .invalid(.powerLevels(error))
            }
        case .create:
            if let violation = Self.check(content, optional: [StateField(key: "room_version", kind: .string)]) {
                return .invalid(violation)
            }
            return createCreatorsValidity(content)
        case .fields(let required, let optional):
            return Self.check(content, required: required, optional: optional).map(StateContentValidity.invalid) ?? .valid
        }
    }

    /// Version 12 `additional_creators` validity; earlier versions ignore the key.
    private func createCreatorsValidity(_ content: JSONView) -> StateContentValidity {
        guard features.contains(.additionalCreators), let additional = content["additional_creators"] else {
            return .valid
        }
        guard let elements = try? additional.elements() else {
            return .invalid(.wrongType("additional_creators", expected: .array))
        }
        guard elements.allSatisfy({ (try? UserId(json: $0)) != nil }) else {
            return .invalid(.invalidElement("additional_creators"))
        }
        return .valid
    }

    /// The first violated field rule, if any.
    private static func check(
        _ content: JSONView, required: [StateField] = [], optional: [StateField] = []
    ) -> StateContentViolation? {
        for field in required {
            guard let value = content[field.key] else {
                return .missingField(field.key)
            }
            if let violation = field.violation(by: value) {
                return violation
            }
        }
        for field in optional {
            if let value = content[field.key], let violation = field.violation(by: value) {
                return violation
            }
        }
        return nil
    }
}

/// The outcome of state-content validation.
package enum StateContentValidity: Sendable, Equatable {
    /// The content has the required shape.
    case valid
    /// The content breaks a rule; readers treat the state key as absent.
    case invalid(StateContentViolation)
    /// No rule exists here for the type; the content is stored and decoded leniently by its consumer.
    case notChecked
}

/// The content shape of a state type with a validation rule.
enum StateContentShape {
    /// `m.room.power_levels`: the version's value rules.
    case powerLevels
    /// `m.room.create`: `room_version` and version 12 `additional_creators`.
    case create
    /// Required and optional fields with their JSON kinds.
    case fields(required: [StateField], optional: [StateField])

    /// The shape of `type`, or `nil` for types without a rule here (spec event schemas; `m.space.child` and
    /// `m.space.parent` without `via` are not links, so they read as absent).
    static func forType(_ type: String) -> StateContentShape? {
        switch type {
        case "m.room.power_levels": .powerLevels
        case "m.room.create": .create
        case "m.room.member": .fields(required: [StateField(key: "membership", kind: .string)], optional: [])
        case "m.room.join_rules": .fields(required: [StateField(key: "join_rule", kind: .string)], optional: [StateField(key: "allow", kind: .array)])
        case "m.room.history_visibility": .fields(required: [StateField(key: "history_visibility", kind: .string)], optional: [])
        case "m.room.guest_access": .fields(required: [StateField(key: "guest_access", kind: .string)], optional: [])
        case "m.room.encryption": .fields(required: [StateField(key: "algorithm", kind: .string)], optional: [])
        case "m.room.name": .fields(required: [StateField(key: "name", kind: .string)], optional: [])
        case "m.room.topic": .fields(required: [StateField(key: "topic", kind: .string)], optional: [])
        case "m.room.avatar": .fields(required: [], optional: [StateField(key: "url", kind: .string)])
        case "m.room.canonical_alias":
            .fields(required: [], optional: [StateField(key: "alias", kind: .string), StateField(key: "alt_aliases", kind: .array, elements: .string)])
        case "m.room.tombstone":
            .fields(required: [StateField(key: "body", kind: .string), StateField(key: "replacement_room", kind: .string)], optional: [])
        case "m.room.pinned_events": .fields(required: [StateField(key: "pinned", kind: .array, elements: .string)], optional: [])
        case "m.room.server_acl":
            .fields(
                required: [],
                optional: [
                    StateField(key: "allow", kind: .array, elements: .string), StateField(key: "deny", kind: .array, elements: .string),
                    StateField(key: "allow_ip_literals", kind: .boolean),
                ])
        case "m.space.child", "m.space.parent": .fields(required: [StateField(key: "via", kind: .array, elements: .string)], optional: [])
        default: nil
        }
    }
}

/// One field rule: a key, its JSON kind and, for arrays, the kind of every element.
struct StateField {
    /// The field's key.
    let key: JSONKey
    /// The field's JSON kind.
    let kind: JSONKind
    /// The kind every element of an array field must have; `nil` for unconstrained arrays and scalars.
    let elements: JSONKind?

    /// A field rule.
    init(key: JSONKey, kind: JSONKind, elements: JSONKind? = nil) {
        self.key = key
        self.kind = kind
        self.elements = elements
    }

    /// The violation `value` commits against this rule, if any.
    func violation(by value: JSONView) -> StateContentViolation? {
        guard value.kind == kind else {
            return .wrongType(key, expected: kind)
        }
        guard let elements, let items = try? value.elements() else {
            return nil
        }
        return items.allSatisfy { $0.kind == elements } ? nil : .invalidElement(key)
    }
}

/// The rule a state event's content broke.
package enum StateContentViolation: Sendable, Equatable {
    /// The content is not an object.
    case contentNotAnObject
    /// A required field is absent.
    case missingField(JSONKey)
    /// A field has another JSON type.
    case wrongType(JSONKey, expected: JSONKind)
    /// An element of an array field has the wrong type or format.
    case invalidElement(JSONKey)
    /// Power levels break the version's value rules.
    case powerLevels(PowerLevelsError)
}
