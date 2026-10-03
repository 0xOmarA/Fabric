import Testing

import FabricJSON
import FabricProtocol

/// Redaction rules that the tuwunel differential (`redactionMatchesTuwunelForEveryRoomVersion`) cannot reach:
/// tuwunel refuses to redact `m.room.create`, and clients never see the federation-only top-level keys.
/// Expected forms are written from the spec fragments (`v1-redactions` to `v11-redactions`).
struct RedactionRulesTests {
    /// `m.room.create` keeps only `creator` up to version 10 and its whole content from version 11 on.
    @Test(arguments: [
        RedactionCase(version: .v1, expected: #"{"content":{"creator":"@a:fabric.test"},"type":"m.room.create"}"#),
        RedactionCase(version: .v6, expected: #"{"content":{"creator":"@a:fabric.test"},"type":"m.room.create"}"#),
        RedactionCase(version: .v10, expected: #"{"content":{"creator":"@a:fabric.test"},"type":"m.room.create"}"#),
        RedactionCase(
            version: .v11,
            expected: #"{"content":{"creator":"@a:fabric.test","m.federate":false,"predecessor":{"room_id":"!old:fabric.test"},"room_version":"11"},"type":"m.room.create"}"#),
        RedactionCase(
            version: .v12,
            expected: #"{"content":{"creator":"@a:fabric.test","m.federate":false,"predecessor":{"room_id":"!old:fabric.test"},"room_version":"11"},"type":"m.room.create"}"#),
    ])
    func createContentSurvivesWholeOnlyFromVersionEleven(_ testCase: RedactionCase) throws {
        // Arrange
        let event = try JSONFixture.view(
            #"{"type":"m.room.create","content":{"creator":"@a:fabric.test","room_version":"11","m.federate":false,"predecessor":{"room_id":"!old:fabric.test"}},"unsigned":{"age":5}}"#)

        // Act
        let redacted = try testCase.version.rules.redact(event)

        // Assert
        #expect(try JSONFixture.canonical(redacted) == JSONFixture.canonical(testCase.expected))
    }

    /// The federation-only keys `origin`, `membership` and `prev_state` survive up to version 10 and are
    /// removed from version 11 on; `unsigned` and unknown top-level keys never survive.
    @Test(arguments: [
        RedactionCase(
            version: .v9,
            expected: #"{"auth_events":[],"content":{},"depth":3,"event_id":"$e","hashes":{"sha256":"h"},"membership":"join","origin":"fabric.test","origin_server_ts":1,"prev_events":[],"prev_state":[],"room_id":"!r:fabric.test","sender":"@a:fabric.test","signatures":{},"type":"m.room.message"}"#),
        RedactionCase(
            version: .v11,
            expected: #"{"auth_events":[],"content":{},"depth":3,"event_id":"$e","hashes":{"sha256":"h"},"origin_server_ts":1,"prev_events":[],"room_id":"!r:fabric.test","sender":"@a:fabric.test","signatures":{},"type":"m.room.message"}"#),
    ])
    func federationTopLevelKeysLoseProtectionInVersionEleven(_ testCase: RedactionCase) throws {
        // Arrange
        let event = try JSONFixture.view(
            #"{"auth_events":[],"content":{"body":"x"},"depth":3,"event_id":"$e","hashes":{"sha256":"h"},"membership":"join","origin":"fabric.test","origin_server_ts":1,"prev_events":[],"prev_state":[],"room_id":"!r:fabric.test","sender":"@a:fabric.test","signatures":{},"type":"m.room.message","unsigned":{"age":1},"extra":true}"#)

        // Act
        let redacted = try testCase.version.rules.redact(event)

        // Assert
        #expect(try JSONFixture.canonical(redacted) == JSONFixture.canonical(testCase.expected))
    }

    /// Version 11 keeps `third_party_invite` reduced to `signed`; a value that is not an object is removed.
    @Test func v11ThirdPartyInviteKeepsOnlySignedAndDropsNonObjects() throws {
        // Arrange
        let rules = KnownRoomVersion.v11.rules
        let object = try JSONFixture.view(
            #"{"type":"m.room.member","content":{"membership":"invite","third_party_invite":{"display_name":"x","signed":{"token":"t"}}}}"#)
        let string = try JSONFixture.view(#"{"type":"m.room.member","content":{"membership":"invite","third_party_invite":"x"}}"#)

        // Act
        let redactedObject = try rules.redact(object)
        let redactedString = try rules.redact(string)

        // Assert
        #expect(
            try JSONFixture.canonical(redactedObject)
                == JSONFixture.canonical(#"{"content":{"membership":"invite","third_party_invite":{"signed":{"token":"t"}}},"type":"m.room.member"}"#))
        #expect(try JSONFixture.canonical(redactedString) == JSONFixture.canonical(#"{"content":{"membership":"invite"},"type":"m.room.member"}"#))
    }

    /// Redacting a redacted event changes nothing, in every version.
    @Test(arguments: KnownRoomVersion.allCases)
    func redactingTwiceEqualsRedactingOnce(_ version: KnownRoomVersion) throws {
        // Arrange
        let event = try JSONFixture.view(
            #"{"type":"m.room.power_levels","state_key":"","sender":"@a:fabric.test","content":{"ban":50,"invite":0,"users":{"@a:fabric.test":100},"extra":1},"unsigned":{"age":1}}"#)
        let rules = version.rules

        // Act
        let once = try rules.redact(event)
        let twice = try rules.redact(try JSONDocument.parse(once.encoded()).root)

        // Assert
        #expect(twice == once)
    }

    /// An event that is not an object, has no string `type`, or has non-object content cannot be redacted.
    @Test func eventsWithoutTheRequiredShapeAreRefused() throws {
        // Arrange
        let rules = KnownRoomVersion.v11.rules
        let array = try JSONFixture.view("[]")
        let untyped = try JSONFixture.view(#"{"content":{}}"#)
        let badContent = try JSONFixture.view(#"{"type":"m.room.message","content":[]}"#)

        // Act
        let errors = [array, untyped, badContent].map { view in
            #expect(throws: RedactionError.self) { try rules.redact(view) }
        }

        // Assert
        #expect(errors == [.notAnObject, .missingType, .contentNotAnObject])
    }
}

/// A version and the expected redacted form of the test's event.
struct RedactionCase: Sendable, CustomTestStringConvertible {
    /// The room version.
    let version: KnownRoomVersion
    /// The expected redacted event.
    let expected: String

    /// The version in test output.
    var testDescription: String { "v\(version.rawValue)" }
}
