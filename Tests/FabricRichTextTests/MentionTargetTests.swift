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

    /// `action` of a `matrix:` URI is read only where the spec gives it a meaning: `join` on a room (or an event of
    /// one), `chat` on a user; a mismatched, unknown, empty or differently cased value is ignored without failing the
    /// parse (spec appendices, "Matrix URI scheme").
    @Test(arguments: [
        ["matrix:u/alice:example.org?action=chat", "@alice:example.org", "chat"],
        ["matrix:r/somewhere:example.org?action=join", "#somewhere:example.org", "join"],
        ["matrix:roomid/somewhere:example.org?via=elsewhere.ca&action=join", "!somewhere:example.org?via=elsewhere.ca", "join"],
        ["matrix:roomid/somewhere:example.org/e/event:example.org?action=join", "!somewhere:example.org/$event:example.org", "join"],
        ["matrix:u/alice:example.org?action=join", "@alice:example.org", "-"],
        ["matrix:r/somewhere:example.org?action=chat", "#somewhere:example.org", "-"],
        ["matrix:u/alice:example.org?action=dance", "@alice:example.org", "-"],
        ["matrix:u/alice:example.org?action=", "@alice:example.org", "-"],
        ["matrix:u/alice:example.org?action=CHAT", "@alice:example.org", "-"],
        ["matrix:u/alice:example.org?action=chat&action=chat", "@alice:example.org", "-"],
        ["https://matrix.to/#/@alice:example.org?action=chat", "@alice:example.org", "-"],
    ])
    func matrixURIActionsAreReadOnlyWhereTheyApply(_ form: [String]) throws {
        // Arrange
        let text = form[0]

        // Act
        let link = try #require(MatrixLink.parse(text))

        // Assert
        #expect(Self.describe(link.target) == form[1])
        #expect(link.action?.rawValue ?? "-" == form[2])
    }

    /// A link that carries an action is written as a `matrix:` URI that reads back as the same target and action, for
    /// identifiers with reserved characters too; `@room` has no URI.
    @Test func matrixURIsWithActionsReadBackAsTheSameLink() throws {
        // Arrange
        let links = [
            MatrixLink(target: .user(try UserId("@al/ice:example.org")), action: .chat),
            MatrixLink(target: .room(.alias(try RoomAlias("#r\u{F6}om:example.org")), via: []), action: .join),
            MatrixLink(target: .room(.id(try RoomId("!opaque/with+chars")), via: [try ServerName("a.example"), try ServerName("[::1]:8448")]), action: .join),
            MatrixLink(target: .event(.id(try RoomId("!r:a.example")), try EventId("$acR1l0raoZnm60CBwAVgqbZqoO/mYU81xysh1u7XcJk"), via: [try ServerName("a.example")]), action: .join),
        ]

        // Act
        let written = links.compactMap(\.matrixURI)
        let parsed = written.map { MatrixLink.parse($0) }

        // Assert
        #expect(written[0] == "matrix:u/al%2Fice:example.org?action=chat")
        #expect(written[3] == "matrix:roomid/r:a.example/e/acR1l0raoZnm60CBwAVgqbZqoO%2FmYU81xysh1u7XcJk?via=a.example&action=join")
        #expect(parsed == links.map { Optional($0) })
        #expect(MatrixLink(target: .roomNotification, action: nil).matrixURI == nil)
    }

    /// An action is dropped from a link whose target it does not apply to, so no link holds an intent the spec says to
    /// ignore.
    @Test func anActionThatDoesNotApplyIsDropped() throws {
        // Arrange
        let user = MentionTarget.user(try UserId("@alice:example.org"))
        let room = MentionTarget.room(.alias(try RoomAlias("#r:example.org")), via: [])

        // Act
        let links = [
            MatrixLink(target: user, action: .join), MatrixLink(target: room, action: .chat), MatrixLink(target: .roomNotification, action: .join),
            MatrixLink(target: user, action: .chat), MatrixLink(target: room, action: .join),
        ]

        // Assert
        #expect(links.map(\.action) == [nil, nil, nil, .chat, .join])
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
