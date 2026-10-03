package import FabricCore
package import FabricJSON

/// Validation of state content before it enters the state map (DC 6.6 `writeKey`, backbone 8.2).
extension RoomVersionRules {
    /// Whether the `content` of a state event of `type` has the shape the spec requires.
    ///
    /// Invalid content still updates its state key, but readers treat the key as absent (C47), so the map
    /// never diverges from the server's keys and a redacted topic or name reads as removed (spec
    /// "Redactions"). The shape of a content type is not restated here: the content type's own decoder
    /// (`RoomTopicContent`, `TombstoneContent`, ...) decides which members are required and what they must
    /// hold, and this function adds only what the state map needs on top (`StateContentRule`), so the map
    /// never calls valid a content its typed view cannot read. Types without a rule are `notChecked`; their
    /// consumers decode leniently. Power levels are checked against the version's value rule without the
    /// creators; the version 12 creator rule is applied when they are read with
    /// `powerLevels(from:creators:)`.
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
            return StateContentRule(RoomCreateContent.self, members: checkedCreateMembers).validity(of: content)
        case .decoded(let rule):
            return rule.validity(of: content)
        }
    }

    /// The create members the state map relies on: `room_version`, and from version 12 `additional_creators`,
    /// which earlier versions ignore however it is written.
    private var checkedCreateMembers: [CheckedMember] {
        features.contains(.additionalCreators)
            ? [.optional("room_version"), .optional("additional_creators")]
            : [.optional("room_version")]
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
    /// `m.room.create`: its content type, with the version's checked members.
    case create
    /// A content type's decoder plus the members the state map checks on top.
    case decoded(StateContentRule)

    /// The shape of `type`, or `nil` for types without a rule here (spec event schemas; `m.space.child` and
    /// `m.space.parent` without `via` are not links, so they read as absent).
    static func forType(_ type: String) -> StateContentShape? {
        switch type {
        case "m.room.power_levels": .powerLevels
        case "m.room.create": .create
        case "m.room.member": .decoded(StateContentRule(MemberContent.self))
        case "m.room.join_rules": .decoded(StateContentRule(JoinRulesContent.self, members: [.optional("allow")]))
        case "m.room.history_visibility": .decoded(StateContentRule(HistoryVisibilityContent.self))
        case "m.room.guest_access": .decoded(StateContentRule(GuestAccessContent.self))
        case "m.room.encryption": .decoded(StateContentRule(RoomEncryptionContent.self))
        case "m.room.name": .decoded(StateContentRule(RoomNameContent.self))
        case "m.room.topic": .decoded(StateContentRule(RoomTopicContent.self))
        case "m.room.avatar": .decoded(StateContentRule(RoomAvatarContent.self, members: [.optional("url")]))
        case "m.room.canonical_alias":
            .decoded(StateContentRule(CanonicalAliasContent.self, members: [.optional("alias"), .optional("alt_aliases")]))
        case "m.room.tombstone": .decoded(StateContentRule(TombstoneContent.self))
        case "m.room.pinned_events": .decoded(StateContentRule(PinnedEventsContent.self))
        case "m.room.server_acl":
            .decoded(
                StateContentRule(
                    ServerACLContent.self, members: [.optional("allow"), .optional("deny"), .optional("allow_ip_literals")]))
        case "m.space.child": .decoded(StateContentRule(SpaceChildContent.self, members: [.required("via")]))
        case "m.space.parent": .decoded(StateContentRule(SpaceParentContent.self, members: [.required("via")]))
        default: nil
        }
    }
}

/// A state type's rule: its content type's decoder, which must accept the content, plus the members the state
/// map checks although that decoder reads them leniently.
///
/// A lenient member that does not decode is left in the decoded value's `extensions`, so a checked member
/// found there is present but unreadable: the typed view would show it as absent while the map called the
/// content valid, which this rule refuses.
struct StateContentRule {
    /// The content type whose decoder defines the required members and every member's form.
    let contentType: any DecodedStateContent.Type
    /// The members checked on top of the decoder.
    let members: [CheckedMember]

    /// A rule for `contentType` that also checks `members`.
    init(_ contentType: any DecodedStateContent.Type, members: [CheckedMember] = []) {
        self.contentType = contentType
        self.members = members
    }

    /// The validity of `content`: undecodable, then the first checked member that breaks its rule, else
    /// valid.
    func validity(of content: JSONView) -> StateContentValidity {
        let decoded: any DecodedStateContent
        do {
            decoded = try contentType.init(json: content)
        } catch {
            return .invalid(.undecodable(error))
        }
        return members.lazy.compactMap { $0.violation(in: content, setAside: decoded.extensions) }.first
            .map(StateContentValidity.invalid) ?? .valid
    }
}

/// A member the state map checks on top of a content type's decoder.
struct CheckedMember {
    /// The member's key.
    let key: JSONKey
    /// Whether the state map needs the member at all.
    let presence: MemberPresence

    /// A member that may be absent but must be readable when present.
    static func optional(_ key: JSONKey) -> CheckedMember {
        CheckedMember(key: key, presence: .optional)
    }

    /// A member that must be present and readable although the content type reads it as optional.
    static func required(_ key: JSONKey) -> CheckedMember {
        CheckedMember(key: key, presence: .required)
    }

    /// The violation of `content` against this member, given the members its decoder set aside.
    func violation(in content: JSONView, setAside: JSONObject) -> StateContentViolation? {
        guard content[key] != nil else {
            switch presence {
            case .required: return .missingField(key)
            case .optional: return nil
            }
        }
        return setAside[key] == nil ? nil : .unreadableField(key)
    }
}

/// Whether the state map needs a checked member.
enum MemberPresence {
    /// The member must be present.
    case required
    /// The member may be absent.
    case optional
}

/// A content type usable as a state rule: it decodes from JSON and keeps the members it did not take,
/// including lenient members that did not decode, in `extensions`.
protocol DecodedStateContent: JSONDecodable {
    /// The members the decoder did not take, in order.
    var extensions: JSONObject { get }
}

/// `m.room.member` content.
extension MemberContent: DecodedStateContent {}
/// `m.room.join_rules` content.
extension JoinRulesContent: DecodedStateContent {}
/// `m.room.history_visibility` content.
extension HistoryVisibilityContent: DecodedStateContent {}
/// `m.room.guest_access` content.
extension GuestAccessContent: DecodedStateContent {}
/// `m.room.encryption` content.
extension RoomEncryptionContent: DecodedStateContent {}
/// `m.room.name` content.
extension RoomNameContent: DecodedStateContent {}
/// `m.room.topic` content.
extension RoomTopicContent: DecodedStateContent {}
/// `m.room.avatar` content.
extension RoomAvatarContent: DecodedStateContent {}
/// `m.room.canonical_alias` content.
extension CanonicalAliasContent: DecodedStateContent {}
/// `m.room.tombstone` content.
extension TombstoneContent: DecodedStateContent {}
/// `m.room.pinned_events` content.
extension PinnedEventsContent: DecodedStateContent {}
/// `m.room.server_acl` content.
extension ServerACLContent: DecodedStateContent {}
/// `m.space.child` content.
extension SpaceChildContent: DecodedStateContent {}
/// `m.space.parent` content.
extension SpaceParentContent: DecodedStateContent {}
/// `m.room.create` content.
extension RoomCreateContent: DecodedStateContent {}

/// The rule a state event's content broke.
package enum StateContentViolation: Sendable, Equatable {
    /// The content is not an object.
    case contentNotAnObject
    /// The type's content decoder refused the content: a member it requires is absent or unreadable.
    case undecodable(JSONDecodingError)
    /// A member the state map requires is absent, though the content type reads it as optional (`via`).
    case missingField(JSONKey)
    /// A checked member is present, but its content type cannot read it and set it aside.
    case unreadableField(JSONKey)
    /// Power levels break the version's value rules.
    case powerLevels(PowerLevelsError)
}
