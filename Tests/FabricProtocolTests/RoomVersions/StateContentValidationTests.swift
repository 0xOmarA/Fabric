import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// State content validation before it enters the state map (DC 6.6; spec event schemas).
struct StateContentValidationTests {
    /// Content its type's decoder refuses, or with a checked member absent or unreadable, is invalid, so a
    /// redacted topic or name reads as removed; a pinned list that is an array stays valid with an entry that is not an
    /// event ID, which readers skip (DC 9.11), while a `pinned` that is not an array is invalid; version 12 checks `additional_creators` and earlier versions
    /// ignore it; types without a rule are not checked.
    @Test(arguments: [
        ValidityCase(type: "m.room.topic", content: #"{"topic":"t"}"#, expected: .valid),
        ValidityCase(
            type: "m.room.topic", content: "{}",
            expected: .invalid(.undecodable(JSONDecodingError(path: [.key("topic")], failure: .missingKey("topic"))))),
        ValidityCase(
            type: "m.room.name", content: #"{"name":5}"#,
            expected: .invalid(
                .undecodable(JSONDecodingError(path: [.key("name")], failure: .typeMismatch(expected: .string, found: .number))))),
        ValidityCase(type: "m.room.member", content: #"{"membership":"join"}"#, expected: .valid),
        ValidityCase(type: "m.room.pinned_events", content: #"{"pinned":["$a",1]}"#, expected: .valid),
        ValidityCase(
            type: "m.room.pinned_events", content: #"{"pinned":"$a"}"#,
            expected: .invalid(
                .undecodable(JSONDecodingError(path: [.key("pinned")], failure: .typeMismatch(expected: .array, found: .string))))),
        ValidityCase(type: "m.room.tombstone", content: #"{"body":"b","replacement_room":"!new:fabric.test"}"#, expected: .valid),
        ValidityCase(type: "m.space.child", content: "{}", expected: .invalid(.missingField("via"))),
        ValidityCase(type: "m.space.child", content: #"{"via":[5]}"#, expected: .invalid(.unreadableField("via"))),
        ValidityCase(type: "m.room.avatar", content: "{}", expected: .valid),
        ValidityCase(type: "m.room.avatar", content: #"{"url":"https://example.org/a.png"}"#, expected: .invalid(.unreadableField("url"))),
        ValidityCase(type: "m.room.canonical_alias", content: #"{"alias":"not-an-alias"}"#, expected: .invalid(.unreadableField("alias"))),
        ValidityCase(type: "m.room.server_acl", content: #"{"allow_ip_literals":"no"}"#, expected: .valid),
        ValidityCase(type: "m.room.server_acl", content: #"{"allow":"good.org"}"#, expected: .valid),
        ValidityCase(type: "m.room.server_acl", content: #"{"deny":5}"#, expected: .valid),
        ValidityCase(type: "m.room.server_acl", content: #"{"allow":["good.org"],"allow_ip_literals":"false"}"#, expected: .valid),
        ValidityCase(type: "m.room.server_acl", content: "[]", expected: .invalid(.contentNotAnObject)),
        ValidityCase(
            type: "m.room.power_levels", content: #"{"ban":"50"}"#, expected: .invalid(.powerLevels(.invalidValue(path: [.key("ban")], .wrongType(.string))))),
        ValidityCase(type: "m.room.create", content: #"{"additional_creators":["nope"]}"#, expected: .invalid(.unreadableField("additional_creators"))),
        ValidityCase(type: "m.room.create", content: #"{"additional_creators":["nope"]}"#, version: .v11, expected: .valid),
        ValidityCase(type: "m.room.create", content: #"{"room_version":7}"#, version: .v11, expected: .invalid(.unreadableField("room_version"))),
        ValidityCase(type: "org.example.state", content: #"{"anything":[]}"#, expected: .notChecked),
        ValidityCase(type: "m.room.topic", content: "[]", expected: .invalid(.contentNotAnObject)),
    ])
    func stateContentIsValidatedPerType(_ testCase: ValidityCase) throws {
        // Arrange
        let rules = testCase.version.rules
        let type = try EventType(testCase.type)
        let content = try JSONFixture.view(testCase.content)

        // Act
        let validity = rules.validateStateContent(type: type, content: content)

        // Assert
        #expect(validity == testCase.expected)
    }

    /// A tombstone whose `replacement_room` is not a room ID cannot be followed by the typed view, so the
    /// state map does not call it valid either.
    @Test func tombstoneWithoutARoomIdReadsAsAbsent() throws {
        // Arrange
        let rules = KnownRoomVersion.v12.rules
        let content = try JSONFixture.view(#"{"body":"moved","replacement_room":"not a room"}"#)

        // Act
        let validity = rules.validateStateContent(type: try EventType("m.room.tombstone"), content: content)
        let decoderFailure = Result { () throws(JSONDecodingError) in try TombstoneContent(json: content) }

        // Assert
        guard case .failure(let error) = decoderFailure else {
            Issue.record("the tombstone decoder accepted a replacement that is not a room ID")
            return
        }
        #expect(error.path == [.key("replacement_room")])
        #expect(validity == .invalid(.undecodable(error)))
    }
}

/// A state type, its content, the room version and the expected validity.
struct ValidityCase: Sendable, CustomTestStringConvertible {
    /// The event type.
    let type: String
    /// The content JSON.
    let content: String
    /// The room version whose rules validate the content.
    let version: KnownRoomVersion
    /// The expected validity.
    let expected: StateContentValidity

    /// A case under `version`, version 12 when not given.
    init(type: String, content: String, version: KnownRoomVersion = .v12, expected: StateContentValidity) {
        self.type = type
        self.content = content
        self.version = version
        self.expected = expected
    }

    /// The type, version and content in test output.
    var testDescription: String { "\(type) v\(version.rawValue) \(content)" }
}
