import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// State content validation before it enters the state map (DC 6.6; spec event schemas).
struct StateContentValidationTests {
    /// Content missing a required field or with a field of the wrong type is invalid, so a redacted topic or
    /// name reads as removed; types without a rule are not checked.
    @Test(arguments: [
        ValidityCase(type: "m.room.topic", content: #"{"topic":"t"}"#, expected: .valid),
        ValidityCase(type: "m.room.topic", content: "{}", expected: .invalid(.missingField("topic"))),
        ValidityCase(type: "m.room.name", content: #"{"name":5}"#, expected: .invalid(.wrongType("name", expected: .string))),
        ValidityCase(type: "m.room.member", content: #"{"membership":"join"}"#, expected: .valid),
        ValidityCase(type: "m.room.pinned_events", content: #"{"pinned":["$a",1]}"#, expected: .invalid(.invalidElement("pinned"))),
        ValidityCase(type: "m.space.child", content: "{}", expected: .invalid(.missingField("via"))),
        ValidityCase(type: "m.room.avatar", content: "{}", expected: .valid),
        ValidityCase(
            type: "m.room.power_levels", content: #"{"ban":"50"}"#, expected: .invalid(.powerLevels(.invalidValue(path: [.key("ban")], .wrongType(.string))))),
        ValidityCase(type: "m.room.create", content: #"{"additional_creators":["nope"]}"#, expected: .invalid(.invalidElement("additional_creators"))),
        ValidityCase(type: "org.example.state", content: #"{"anything":[]}"#, expected: .notChecked),
        ValidityCase(type: "m.room.topic", content: "[]", expected: .invalid(.contentNotAnObject)),
    ])
    func stateContentIsValidatedPerType(_ testCase: ValidityCase) throws {
        // Arrange
        let rules = KnownRoomVersion.v12.rules
        let type = try EventType(testCase.type)
        let content = try JSONFixture.view(testCase.content)

        // Act
        let validity = rules.validateStateContent(type: type, content: content)

        // Assert
        #expect(validity == testCase.expected)
    }
}

/// A state type, its content and the expected validity.
struct ValidityCase: Sendable, CustomTestStringConvertible {
    /// The event type.
    let type: String
    /// The content JSON.
    let content: String
    /// The expected validity.
    let expected: StateContentValidity

    /// The type and content in test output.
    var testDescription: String { "\(type) \(content)" }
}
