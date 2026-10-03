import FabricCore
import FabricJSON
import Testing

/// Identifier grammar and byte identity (backbone 8.5; spec appendices, "Identifier Grammar").
struct IdentifierTests {
    /// Weaker oracle: no counterpart observes Swift value identity, so the test pins the specification's
    /// byte-string semantics against Swift's own canonical-equivalence `String` equality.
    @Test func identifiersCompareByBytesUnderNormalisation() throws {
        // Arrange
        let precomposed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        let aliases = [try RoomAlias("#\(precomposed):example.org"), try RoomAlias("#\(decomposed):example.org")]
        let users = [try UserId("@\(precomposed):example.org"), try UserId("@\(decomposed):example.org")]
        let rooms = [try RoomId("!\(precomposed)"), try RoomId("!\(decomposed)")]

        // Act
        let swiftStringsEqual = precomposed == decomposed
        let distinctAliases = Set(aliases).count
        let distinctUsers = Set(users).count
        let distinctRooms = Set(rooms).count
        let order = rooms.sorted().map(\.rawValue)

        // Assert
        #expect(swiftStringsEqual)
        #expect(aliases[0] != aliases[1])
        #expect(distinctAliases == 2)
        #expect(distinctUsers == 2)
        #expect(distinctRooms == 2)
        #expect(order == ["!\(decomposed)", "!\(precomposed)"])
        #expect(try RoomId("!\(precomposed)") == rooms[0])
    }

    @Test func receivedUserIdsAcceptHistoricalLocalpartsAndStrictOnesDoNot() throws {
        // Arrange
        let historical = ["@Upper:example.org", "@:example.org", "@sp ace!:matrix.org:8448", "@caf\u{E9}:[1234:5678::abcd]"]

        // Act
        let lenient = try historical.map { try UserId($0).server.rawValue }
        let strict = historical.map { text in Result { try UserId(strict: text) }.map(\.rawValue) }
        let valid = try UserId(strict: "@alice.b_c=d-e/f+g:example.org")

        // Assert
        #expect(lenient == ["example.org", "example.org", "matrix.org:8448", "[1234:5678::abcd]"])
        #expect(strict.allSatisfy { (try? $0.get()) == nil })
        #expect(valid.server.rawValue == "example.org")
    }

    @Test func identifierGrammarViolationsAreTypedErrors() throws {
        // Arrange
        let tooLong = "@" + String(repeating: "a", count: 243) + ":example.org"

        // Act
        let failures: [IdentifierError?] = [
            Self.failure { () throws(IdentifierError) in try UserId("alice:example.org") },
            Self.failure { () throws(IdentifierError) in try UserId("@alice") },
            Self.failure { () throws(IdentifierError) in try UserId("@alice:exa_mple.org") },
            Self.failure { () throws(IdentifierError) in try UserId(tooLong) },
            Self.failure { () throws(IdentifierError) in try UserId("@al\u{0}ice:example.org") },
            Self.failure { () throws(IdentifierError) in try RoomId("!") },
            Self.failure { () throws(IdentifierError) in try EventId("event") },
            Self.failure { () throws(IdentifierError) in try MxcUri("mxc://example.org/bad/id") },
            Self.failure { () throws(IdentifierError) in try AccountKey("ABCDEF0123456789abcdef0123456789") },
            Self.failure { () throws(IdentifierError) in try ServerName("example.org:123456") },
        ]

        // Assert
        #expect(
            failures == [
                .missingSigil(expected: "@"), .missingServerName, .invalidServerName, .tooLong(bytes: 256, limit: 255),
                .containsNul, .empty, .missingSigil(expected: "$"), .invalidFormat, .invalidFormat, .invalidServerName,
            ])
    }

    @Test func contentUriSplitsIntoServerAndMediaId() throws {
        // Arrange
        let text = "mxc://matrix.org:8448/AbC-12_x"

        // Act
        let uri = try MxcUri(text)

        // Assert
        #expect(uri.server.rawValue == "matrix.org:8448")
        #expect(uri.mediaId == "AbC-12_x")
        #expect(uri.rawValue == text)
    }

    @Test func generatedTransactionIdsHaveFabricsFormatAndDiffer() throws {
        // Arrange
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

        // Act
        let identifiers = (0..<100).map { _ in TransactionId.generate().rawValue }

        // Assert
        #expect(identifiers.allSatisfy { $0.hasPrefix("fab") && $0.count == 25 })
        #expect(identifiers.allSatisfy { $0.dropFirst(3).allSatisfy(alphabet.contains) })
        #expect(Set(identifiers).count == 100)
    }

    @Test func malformedIdentifierInJSONDecodesAsConstraintViolation() throws {
        // Arrange
        let document = try JSONDocument.parse(Array(#"[{"sender":"@ok:example.org"},{"sender":"no-sigil"}]"#.utf8))

        // Act
        let senders = try document.root.elements().map { element in
            Result { try element.decode(UserId.self, at: "sender") }
        }

        // Assert
        #expect(try senders[0].get().rawValue == "@ok:example.org")
        #expect(throws: JSONDecodingError(
            path: [.key("sender")],
            failure: .constraint(JSONConstraintViolation(rule: "identifier.userId.missingSigil")))
        ) {
            try senders[1].get()
        }
    }

    @Test func notificationIdentifiersCarryTheFormatPrefixAndAccountPrefix() throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")

        // Act
        let prefix = NotificationIdentifier.accountPrefix(account)
        let identifier = try NotificationIdentifier(prefix + "t1.m.12.34")
        let refused = Result { try NotificationIdentifier("other.12") }

        // Assert
        #expect(prefix == "fab1.0123456789abcdef0123456789abcdef.")
        #expect(identifier.rawValue.hasPrefix(prefix))
        #expect(throws: IdentifierError.invalidFormat) { try refused.get() }
        #expect(identifier.jsonValue() == .string("fab1.0123456789abcdef0123456789abcdef.t1.m.12.34"))
    }

    /// The identifier error a construction throws, or `nil` when it succeeds.
    private static func failure<Value>(_ make: () throws(IdentifierError) -> Value) -> IdentifierError? {
        do {
            _ = try make()
            return nil
        } catch {
            return error
        }
    }
}
