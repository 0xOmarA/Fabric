import Testing

import FabricCore
import FabricJSON
import FabricProtocol

extension FabricProtocolSuite {
    /// State validation and the content types' decoders read every checked state type alike, over the
    /// specification's own examples and mutations of them (spec event schemas; DC 6.6).
    @Suite struct StateContentAgreementTests {
        /// The content decoder of every state type validation checks, except power levels, whose value rule
        /// depends on the room version and is tested on its own.
        private static let decoders: [String: StateContentDecoder] = [
            "m.room.create": { view throws(JSONDecodingError) in _ = try RoomCreateContent(json: view) },
            "m.room.member": { view throws(JSONDecodingError) in _ = try MemberContent(json: view) },
            "m.room.join_rules": { view throws(JSONDecodingError) in _ = try JoinRulesContent(json: view) },
            "m.room.history_visibility": { view throws(JSONDecodingError) in _ = try HistoryVisibilityContent(json: view) },
            "m.room.guest_access": { view throws(JSONDecodingError) in _ = try GuestAccessContent(json: view) },
            "m.room.encryption": { view throws(JSONDecodingError) in _ = try RoomEncryptionContent(json: view) },
            "m.room.name": { view throws(JSONDecodingError) in _ = try RoomNameContent(json: view) },
            "m.room.topic": { view throws(JSONDecodingError) in _ = try RoomTopicContent(json: view) },
            "m.room.avatar": { view throws(JSONDecodingError) in _ = try RoomAvatarContent(json: view) },
            "m.room.canonical_alias": { view throws(JSONDecodingError) in _ = try CanonicalAliasContent(json: view) },
            "m.room.tombstone": { view throws(JSONDecodingError) in _ = try TombstoneContent(json: view) },
            "m.room.pinned_events": { view throws(JSONDecodingError) in _ = try PinnedEventsContent(json: view) },
            "m.room.server_acl": { view throws(JSONDecodingError) in _ = try ServerACLContent(json: view) },
            "m.space.child": { view throws(JSONDecodingError) in _ = try SpaceChildContent(json: view) },
            "m.space.parent": { view throws(JSONDecodingError) in _ = try SpaceParentContent(json: view) },
        ]

        /// Every specification example of a state type is valid, exactly the types listed here (plus power
        /// levels) are checked, and every checked type has at least one example, so a type gaining or losing
        /// a rule is noticed.
        @Test func everySpecExampleOfACheckedStateTypeIsValid() throws {
            // Arrange
            let rules = KnownRoomVersion.v12.rules
            let examples = try SpecExample.all().filter { $0.event.objectMember("state_key") != nil }

            // Act
            let verdicts = try examples.map { example in
                StateVerdict(
                    name: example.name, type: example.type,
                    validity: rules.validateStateContent(type: try EventType(example.type), content: try example.contentView()))
            }

            // Assert
            let checked = Set(verdicts.filter { $0.validity != .notChecked }.map(\.type))
            #expect(checked == Set(Self.decoders.keys).union(["m.room.power_levels"]))
            let refused = verdicts.filter { $0.validity != .valid && $0.validity != .notChecked }
            #expect(refused.isEmpty, "\(refused.map { "\($0.name): \($0.validity)" })")
        }

        /// For every checked type, over each example and every mutation of one of its members (removed,
        /// `null`, a number, a string that is no identifier, an empty array), validation calls the content
        /// undecodable exactly when the type's decoder refuses it, with the decoder's own error, and never
        /// calls valid a content the decoder cannot read.
        @Test func validationAgreesWithTheContentDecoders() throws {
            // Arrange
            let rules = KnownRoomVersion.v12.rules
            let examples = try SpecExample.all().filter { Self.decoders[$0.type] != nil && $0.event.objectMember("state_key") != nil }
            let contents = examples.flatMap { example in
                Self.mutations(of: example.content).map { MutatedContent(type: example.type, content: $0) }
            }

            // Act
            let disagreements = try contents.compactMap { mutated -> String? in
                let view = try Support.parse(String(decoding: mutated.content.encoded(), as: UTF8.self))
                let validity = rules.validateStateContent(type: try EventType(mutated.type), content: view)
                let decoder = try #require(Self.decoders[mutated.type])
                let decoded = Result { () throws(JSONDecodingError) in try decoder(view) }
                return Self.agrees(validity: validity, decoded: decoded) ? nil : "\(mutated.type) \(mutated.content): \(validity)"
            }

            // Assert
            #expect(contents.count > 100, "only \(contents.count) contents were checked")
            #expect(disagreements.isEmpty, "\(disagreements)")
        }

        /// Whether a validity matches the decoder's result: a refusal is `undecodable` with the same error,
        /// and an accepted content is anything but `undecodable`.
        private static func agrees(validity: StateContentValidity, decoded: Result<Void, JSONDecodingError>) -> Bool {
            switch (validity, decoded) {
            case (.invalid(.undecodable(let reported)), .failure(let error)): reported == error
            case (_, .failure): false
            case (.invalid(.undecodable), .success): false
            case (_, .success): true
            }
        }

        /// The content itself, then for each member: removed, `null`, `5`, `"not an id"` and `[]`.
        private static func mutations(of content: JSONValue) -> [JSONValue] {
            guard case .object(let object) = content else {
                return [content]
            }
            let replacements: [JSONValue] = [.null, 5, "not an id", .array([])]
            return [content]
                + object.members.flatMap { member -> [JSONValue] in
                    let removed = JSONValue.object(JSONObject(members: object.members.filter { $0.key != member.key }))
                    return [removed]
                        + replacements.map { replacement in
                            var changed = object
                            changed[member.key] = replacement
                            return .object(changed)
                        }
                }
        }
    }
}

/// A decoder of one state type's content that reports only whether it accepted the content.
typealias StateContentDecoder = @Sendable (JSONView) throws(JSONDecodingError) -> Void

/// The validity of one specification example.
struct StateVerdict {
    /// The example's name.
    let name: String
    /// The example's event type.
    let type: String
    /// What validation said.
    let validity: StateContentValidity
}

/// A content derived from a specification example, with its event type.
struct MutatedContent {
    /// The event type.
    let type: String
    /// The content.
    let content: JSONValue
}

/// Reading parts of a specification example.
extension SpecExample {
    /// The example's content as a view.
    func contentView() throws -> JSONView {
        try Support.parse(String(decoding: content.encoded(), as: UTF8.self))
    }
}

/// Reading a member of a JSON object value.
extension JSONValue {
    /// The member `key` when the value is an object that has it.
    func objectMember(_ key: JSONKey) -> JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object[key]
    }
}
