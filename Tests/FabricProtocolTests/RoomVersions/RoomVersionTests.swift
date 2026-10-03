import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Room version identification and the per-version rule table (spec "Room Versions", feature matrix).
struct RoomVersionTests {
    /// Only the exact strings `1` to `12` are known; other texts stay unknown, compared by bytes.
    @Test func onlyExactVersionStringsAreKnown() throws {
        // Arrange
        let texts = ["1", "12", "01", "1.0", "org.example.v1"]

        // Act
        let versions = try texts.map { RoomVersion(try RoomVersionId($0)) }

        // Assert
        #expect(
            versions == [
                .known(.v1), .known(.v12), .unknown(try RoomVersionId("01")), .unknown(try RoomVersionId("1.0")),
                .unknown(try RoomVersionId("org.example.v1")),
            ])
        #expect(RoomVersion.implied == .known(.v1))
    }

    /// The rule table matches the spec per version: redaction algorithm, value rule, event and room ID formats,
    /// `redacts` location and the feature matrix.
    @Test func ruleTableMatchesTheSpecPerVersion() {
        // Arrange
        let versions = KnownRoomVersion.allCases

        // Act
        let rules = versions.map(\.rules)

        // Assert
        #expect(rules.map(\.redaction) == [.v1, .v1, .v1, .v1, .v1, .v6, .v6, .v8, .v9, .v9, .v11, .v11])
        #expect(rules.map(\.eventIdFormat) == [.serverScoped, .serverScoped, .referenceHashBase64] + Array(repeating: .referenceHashURLSafeBase64, count: 9))
        #expect(rules.map(\.roomIdFormat) == Array(repeating: .serverScoped, count: 11) + [.createEventHash])
        #expect(rules.map(\.redactsLocation) == Array(repeating: .topLevel, count: 10) + [.content, .content])
        #expect(rules.map { $0.features.contains(.knocking) } == Array(repeating: false, count: 6) + Array(repeating: true, count: 6))
        #expect(rules.map { $0.features.contains(.restrictedJoinRule) } == Array(repeating: false, count: 7) + Array(repeating: true, count: 5))
        #expect(rules.map { $0.features.contains(.knockRestrictedJoinRule) } == Array(repeating: false, count: 9) + Array(repeating: true, count: 3))
        #expect(rules.map(\.creatorPrivilege) == Array(repeating: .powerLevelsOnly, count: 11) + [.aboveEveryInteger])
    }
}
