import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Power level values per room version (spec `v1-stringy-power-levels`, `v1-floaty-power-levels`, v10
/// integer-only power levels). Expected outcomes are written out per version from the spec text, never
/// derived from `RoomVersionRules`.
struct PowerLevelRulesTests {
    /// Integer strings with whitespace, a sign and leading zeroes are levels in versions 1 to 9 and refused
    /// from version 10 on (DC 6.6).
    @Test(arguments: [
        StringLevelCase(version: .v1, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v2, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v3, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v4, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v5, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v6, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v7, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v8, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v9, outcome: .levels(ban: 50, user: 75, event: 100)),
        StringLevelCase(version: .v10, outcome: .refused(.invalidValue(path: [.key("ban")], .wrongType(.string)))),
        StringLevelCase(version: .v11, outcome: .refused(.invalidValue(path: [.key("ban")], .wrongType(.string)))),
        StringLevelCase(version: .v12, outcome: .refused(.invalidValue(path: [.key("ban")], .wrongType(.string)))),
    ])
    func powerLevelStringIntegersByVersion(_ testCase: StringLevelCase) throws {
        // Arrange
        let content = try JSONFixture.view(#"{"ban":" 50 ","users":{"@a:fabric.test":"+075"},"events":{"m.room.name":"000100"}}"#)
        let rules = testCase.version.rules
        let creators = try RoomCreators.single(try UserId("@creator:fabric.test"), rules: rules)

        // Act
        let outcome = LevelOutcome.of { () throws(PowerLevelsError) in try rules.powerLevels(from: content, creators: creators) }

        // Assert
        #expect(outcome == testCase.outcome)
    }

    /// Floats are truncated toward zero after applying the exponent in versions 1 to 5 and refused from
    /// version 6 on, where canonical JSON forbids them.
    @Test(arguments: [
        FloatLevelCase(version: .v1, outcome: .levels(ban: 51146, user: -7, event: 50)),
        FloatLevelCase(version: .v5, outcome: .levels(ban: 51146, user: -7, event: 50)),
        FloatLevelCase(version: .v6, outcome: .refused(.invalidValue(path: [.key("ban")], .notAnInteger("5.114698E4")))),
        FloatLevelCase(version: .v9, outcome: .refused(.invalidValue(path: [.key("ban")], .notAnInteger("5.114698E4")))),
        FloatLevelCase(version: .v12, outcome: .refused(.invalidValue(path: [.key("ban")], .notAnInteger("5.114698E4")))),
    ])
    func floatPowerLevelsAreTruncatedOnlyUpToVersionFive(_ testCase: FloatLevelCase) throws {
        // Arrange
        let content = try JSONFixture.view(#"{"ban":5.114698E4,"users":{"@a:fabric.test":-7.9},"events":{"m.room.name":50.57}}"#)
        let rules = testCase.version.rules
        let creators = try RoomCreators.single(try UserId("@creator:fabric.test"), rules: rules)

        // Act
        let outcome = LevelOutcome.of { () throws(PowerLevelsError) in try rules.powerLevels(from: content, creators: creators) }

        // Assert
        #expect(outcome == testCase.outcome)
    }

    /// Text that is not a decimal integer, and integers beyond ±(2^53 − 1), are refused even where strings
    /// are allowed.
    @Test(arguments: [
        BadStringCase(text: "1.5", error: .notAnInteger("1.5")),
        BadStringCase(text: "5 0", error: .notAnInteger("5 0")),
        BadStringCase(text: "", error: .notAnInteger("")),
        BadStringCase(text: "+-1", error: .notAnInteger("+-1")),
        BadStringCase(text: "0x10", error: .notAnInteger("0x10")),
        BadStringCase(text: "9007199254740992", error: .outOfRange("9007199254740992")),
        BadStringCase(text: "-99999999999999999999", error: .outOfRange("-99999999999999999999")),
    ])
    func malformedIntegerStringsAreRefused(_ testCase: BadStringCase) throws {
        // Arrange
        let value = try JSONFixture.view("\"\(testCase.text)\"")

        // Act
        let error = #expect(throws: PowerLevelValueError.self) { try PowerLevelValueRule.integersAndStrings.level(from: value) }

        // Assert
        #expect(error == testCase.error)
    }

    /// The largest canonical integers are accepted as strings, with leading zeroes and a sign.
    @Test func boundaryIntegerStringsAreAccepted() throws {
        // Arrange
        let largest = try JSONFixture.view(#"" 0009007199254740991 ""#)
        let smallest = try JSONFixture.view(#""-9007199254740991""#)

        // Act
        let levels = [
            try PowerLevelValueRule.integersAndStrings.level(from: largest), try PowerLevelValueRule.integersAndStrings.level(from: smallest),
        ]

        // Assert
        #expect(levels == [9_007_199_254_740_991, -9_007_199_254_740_991])
    }

    /// Defaults apply to absent fields: ban, kick and redact 50, invite and events 0, state 50, `@room` 50.
    @Test func absentFieldsTakeTheSpecDefaults() throws {
        // Arrange
        let content = try JSONFixture.view(#"{"users":{"@a:fabric.test":10}}"#)
        let rules = KnownRoomVersion.v11.rules
        let creators = try RoomCreators.single(try UserId("@creator:fabric.test"), rules: rules)

        // Act
        let levels = try rules.powerLevels(from: content, creators: creators)

        // Assert
        #expect([levels.ban, levels.kick, levels.redact, levels.invite, levels.eventsDefault, levels.stateDefault, levels.usersDefault] == [50, 50, 50, 0, 0, 50, 0])
        #expect(levels.roomNotificationLevel == 50)
        #expect(levels.requiredLevel(toSend: try EventType("m.room.topic"), as: .state) == 50)
        #expect(levels.requiredLevel(toSend: try EventType("m.room.message"), as: .message) == 0)
    }

    /// A `users` key that is not a user ID refuses the whole content.
    @Test func usersKeyThatIsNotAUserIdIsRefused() throws {
        // Arrange
        let content = try JSONFixture.view(#"{"users":{"bob":50}}"#)
        let rules = KnownRoomVersion.v9.rules
        let creators = try RoomCreators.single(try UserId("@creator:fabric.test"), rules: rules)

        // Act
        let error = #expect(throws: PowerLevelsError.self) { try rules.powerLevels(from: content, creators: creators) }

        // Assert
        #expect(error == .invalidUserId("bob"))
    }
}

/// One version's expected reading of the integer-string content.
struct StringLevelCase: Sendable, CustomTestStringConvertible {
    /// The room version.
    let version: KnownRoomVersion
    /// The expected outcome.
    let outcome: LevelOutcome

    /// The version in test output.
    var testDescription: String { "v\(version.rawValue)" }
}

/// One version's expected reading of the float content.
struct FloatLevelCase: Sendable, CustomTestStringConvertible {
    /// The room version.
    let version: KnownRoomVersion
    /// The expected outcome.
    let outcome: LevelOutcome

    /// The version in test output.
    var testDescription: String { "v\(version.rawValue)" }
}

/// A malformed integer string and its expected error.
struct BadStringCase: Sendable, CustomTestStringConvertible {
    /// The string's text.
    let text: String
    /// The expected error.
    let error: PowerLevelValueError

    /// The text in test output.
    var testDescription: String { "\"\(text)\"" }
}

/// The observable result of reading the fixture content: three of its levels, or the error.
enum LevelOutcome: Sendable, Equatable {
    /// `ban`, the level of `@a:fabric.test` and the level of `m.room.name`.
    case levels(ban: Int64, user: Int64?, event: Int64?)
    /// The content was refused.
    case refused(PowerLevelsError)

    /// The outcome of `read`.
    static func of(_ read: () throws(PowerLevelsError) -> RoomPowerLevels) -> LevelOutcome {
        do {
            let levels = try read()
            let user = (try? UserId("@a:fabric.test")).flatMap { levels.users[$0] }
            let event = (try? EventType("m.room.name")).flatMap { levels.events[$0] }
            return .levels(ban: levels.ban, user: user, event: event)
        } catch {
            return .refused(error)
        }
    }
}

/// Creators of test rooms.
extension RoomCreators {
    /// The creators of a room of `rules` created by `user` without additional creators.
    static func single(_ user: UserId, rules: RoomVersionRules) throws -> RoomCreators {
        try rules.creators(createSender: user, content: JSONFixture.view("{}"))
    }
}
