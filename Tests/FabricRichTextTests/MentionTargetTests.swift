import FabricCore
import Testing

@testable import FabricRichText

/// matrix.to permalinks and `matrix:` URIs (spec appendices, "URIs"), read and written.
struct MentionTargetTests {
    /// The spec's examples of both forms name the same targets.
    @Test(arguments: [
        ["https://matrix.to/#/%23somewhere:example.org", "matrix:r/somewhere:example.org", "#somewhere:example.org"],
        ["https://matrix.to/#/!somewhere:example.org?via=elsewhere.ca", "matrix:roomid/somewhere:example.org?via=elsewhere.ca", "!somewhere:example.org?via=elsewhere.ca"],
        [
            "https://matrix.to/#/!somewhere:example.org/$event:example.org?via=elsewhere.ca",
            "matrix:roomid/somewhere:example.org/e/event:example.org?via=elsewhere.ca", "!somewhere:example.org/$event:example.org?via=elsewhere.ca",
        ],
        ["https://matrix.to/#/%40alice%3Aexample.org", "matrix:u/alice:example.org?action=chat", "@alice:example.org"],
    ])
    func specExamplesOfBothFormsNameTheSameTarget(_ forms: [String]) {
        // Arrange
        let links = Array(forms.prefix(2))

        // Act
        let targets = links.map { MentionTarget.fromLink($0) }

        // Assert
        #expect(targets.map { $0.map(Self.describe) } == [forms[2], forms[2]])
    }

    /// A written permalink reads back as the same target, with `#` and other reserved characters encoded.
    @Test func writtenPermalinksReadBackAsTheSameTarget() throws {
        // Arrange
        let targets: [MentionTarget] = [
            .user(try UserId("@al/ice:example.org")), .room(.alias(try RoomAlias("#r\u{F6}om:example.org")), via: []),
            .event(.id(try RoomId("!opaque/with+chars")), try EventId("$e/v=1"), via: [try ServerName("example.org"), try ServerName("[::1]:8448")]),
        ]

        // Act
        let links = targets.compactMap(\.matrixToURL)
        let parsed = links.map { MentionTarget.fromLink($0) }

        // Assert
        #expect(links[1] == "https://matrix.to/#/%23r%C3%B6om:example.org")
        #expect(parsed == targets.map { Optional($0) })
    }

    /// Links that are not permalinks, or name nothing valid, are not mentions; `@room` has no link.
    @Test func nonPermalinksAndInvalidTargetsAreNotMentions() {
        // Arrange
        let links = ["https://example.org/#/@a:b.c", "https://matrix.to/#/+group:example.org", "matrix:x/thing", "matrix:u/", "https://matrix.to/#/@nocolon"]

        // Act
        let targets = links.map { MentionTarget.fromLink($0) }

        // Assert
        #expect(targets == [nil, nil, nil, nil, nil])
        #expect(MentionTarget.roomNotification.matrixToURL == nil)
    }

    /// A target as text: identifier, event and via servers.
    private static func describe(_ target: MentionTarget) -> String {
        switch target {
        case .user(let user): user.rawValue
        case .room(let room, let via): room.rawValue + (via.isEmpty ? "" : "?via=" + via.map(\.rawValue).joined(separator: ","))
        case .event(let room, let event, let via):
            "\(room.rawValue)/\(event.rawValue)" + (via.isEmpty ? "" : "?via=" + via.map(\.rawValue).joined(separator: ","))
        case .roomNotification: "@room"
        }
    }
}
