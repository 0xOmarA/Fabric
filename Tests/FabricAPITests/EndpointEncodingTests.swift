import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// How endpoints render their paths, queries and bodies as request bytes.
struct EndpointEncodingTests {
    /// Path parameters are percent-encoded as RFC 3986 segments: an alias with `#` and `:`, an event ID
    /// with `$` and `/`, a state key with a slash and non-ASCII text come out as single segments that
    /// decode back to the value, and the encoder agrees with Python's `urllib.parse.quote(safe="")` on a
    /// corpus of awkward strings.
    @Test func pathParametersArePercentEncoded() throws {
        // Arrange
        let alias = GetRoomIdByAlias(roomAlias: try RoomAlias("#room:example.org"))
        let event = GetOneRoomEvent(roomId: try RoomId("!abc:example.org"), eventId: try EventId("$a/b+c=d"))
        let state = GetRoomStateWithKey(
            roomId: try RoomId("!r:s"), eventType: try EventType("m.room.member"), stateKey: StateKey("@é/ü?x#y"))
        let corpus = [
            "#alias:server", "a/b", "?x=1&y=2", "é", "😀", "100%", "a b", "~-._", "+=", "%2F", "line\nbreak", "@user:example.org",
            "$event/with+chars==", "!room:example.org", "", "ß", "İstanbul", "日本語",
        ]
        let python = try SpecFixtures.runPython(Self.quoter, arguments: [], input: Data(JSONValue.array(corpus.map { .string($0) }).encoded()))
        #expect(python.status == 0, "\(python.standardError)")
        let expected = try JSONDocument.parse(python.standardOutput).root.decode([String].self)

        // Act
        let encoded = corpus.map { PercentEncoding.encode($0) }

        // Assert
        #expect(alias.path.encoded == "/_matrix/client/v3/directory/room/%23room%3Aexample.org")
        #expect(event.path.encoded == "/_matrix/client/v3/rooms/%21abc%3Aexample.org/event/%24a%2Fb%2Bc%3Dd")
        #expect(
            state.path.encoded
                == "/_matrix/client/v3/rooms/%21r%3As/state/m.room.member/%40%C3%A9%2F%C3%BC%3Fx%23y")
        #expect(encoded == expected)
        #expect(encoded.allSatisfy { !$0.contains("/") && !$0.contains("#") && !$0.contains("?") })
    }

    /// An empty literal segment at the end renders the trailing slash two spec paths carry.
    @Test func trailingEmptySegmentRendersTrailingSlash() {
        // Arrange
        let request = GetPushRules()

        // Act
        let target = request.target

        // Assert
        #expect(target == "/_matrix/client/v3/pushrules/")
    }

    /// Numbers, booleans and durations reach the query as plain ASCII digits and words, byte for byte what
    /// the `en_US_POSIX` baseline gives, whatever locale the process runs under: the `locale` suite runs
    /// this test under `tr_TR`, `ar_EG` and `fa_IR` (BB-A18, C105).
    @Test func requestsAreLocaleIndependentWireBytes() throws {
        // Arrange
        let messages = GetRoomEvents(roomId: try RoomId("!r:s"), dir: .b, limit: 1_234_567)
        let sync = Sync(
            since: try SyncToken("s72594_4483_1934"), fullState: true, serverTimeout: .seconds(30), useStateAfter: false,
            profile: .standard)
        let notifications = GetNotifications(from: "٣٢", limit: -5)
        let upload = GetContentAuthed(serverName: try ServerName("example.org"), mediaId: "abc", serverTimeout: .milliseconds(1_500_000))

        // Act
        let targets = [messages.target, sync.target, notifications.target, upload.target]

        // Assert
        #expect(
            targets == [
                "/_matrix/client/v3/rooms/%21r%3As/messages?dir=b&limit=1234567",
                "/_matrix/client/v3/sync?since=s72594_4483_1934&full_state=true&timeout=30000&use_state_after=false",
                "/_matrix/client/v3/notifications?from=%D9%A3%D9%A2&limit=-5",
                "/_matrix/client/v1/media/download/example.org/abc?timeout_ms=1500000",
            ])
        #expect(targets.allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } })
    }

    /// Array parameters repeat their name, in the order given.
    @Test func arrayQueryParametersRepeatTheirName() throws {
        // Arrange
        let join = JoinRoom(
            roomIdOrAlias: try RoomOrAlias("#room:example.org"), via: [try ServerName("a.example"), try ServerName("b.example:8448")])

        // Act
        let target = join.target

        // Assert
        #expect(target == "/_matrix/client/v3/join/%23room%3Aexample.org?via=a.example&via=b.example%3A8448")
    }

    /// A JSON body is compact, in the order of the content the caller built, and the same bytes every time
    /// the request is rendered, so a retry sends what the first attempt sent.
    @Test func jsonBodyIsCompactAndStable() throws {
        // Arrange
        let content = JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "hello"),
        ])
        let request = SendMessage(
            roomId: try RoomId("!r:s"), eventType: try EventType("m.room.message"), txnId: try TransactionId("txn1"), content: content)

        // Act
        let first = request.body
        let second = request.body

        // Assert
        #expect(first == .json(EncodedJSON(.object(content))))
        #expect(first == second)
        guard case .json(let encoded) = first else {
            Issue.record("body is not JSON")
            return
        }
        #expect(String(decoding: encoded.bytes, as: UTF8.self) == "{\"msgtype\":\"m.text\",\"body\":\"hello\"}")
    }

    /// A map keyed by data (user IDs, device IDs) encodes its keys sorted by their bytes, so two maps with
    /// the same entries produce the same request whatever order they were built in.
    @Test func keyedMapsEncodeSortedByKey() throws {
        // Arrange
        let forward = JSONMap<[String]>([JSONKey("@a:s"): ["D1"], JSONKey("@b:s"): ["D2"], JSONKey("@é:s"): []])
        let backward = JSONMap<[String]>([JSONKey("@é:s"): [], JSONKey("@b:s"): ["D2"], JSONKey("@a:s"): ["D1"]])

        // Act
        let first = forward.jsonValue().encoded()
        let second = backward.jsonValue().encoded()

        // Assert
        #expect(first == second)
        #expect(String(decoding: first, as: UTF8.self) == "{\"@a:s\":[\"D1\"],\"@b:s\":[\"D2\"],\"@é:s\":[]}")
    }

    /// A request whose body the spec requires but whose members are all optional can be built without
    /// naming the body, and sends `{}`.
    @Test func requiredBodyWithOptionalMembersDefaultsToAnEmptyObject() throws {
        // Arrange
        let join = JoinRoomById(roomId: try RoomId("!r:s"))

        // Act
        let body = join.body

        // Assert
        #expect(body == .json(EncodedJSON(.object(JSONObject()))))
    }

    /// The URL of a request on a homeserver is the base text, the encoded path and the query, and an
    /// absolute endpoint ignores the homeserver.
    @Test func requestUrlJoinsBaseAndTargetAndAbsoluteEndpointsIgnoreTheBase() throws {
        // Arrange
        let homeserver = try HomeserverURL(validating: "https://matrix.example.org/")
        let messages = GetRoomEvents(roomId: try RoomId("!r:s"), dir: .f)
        let token = OAuthToken(
            endpoint: try EndpointURL("https://auth.example.org/oauth2/token"),
            request: OAuthTokenRequest(clientId: "client", grant: .refreshToken(RefreshToken("r1"))))

        // Act
        let messagesURL = try messages.url(on: homeserver)
        let tokenURL = try token.url(on: homeserver)

        // Assert
        #expect(messagesURL.absoluteString == "https://matrix.example.org/_matrix/client/v3/rooms/%21r%3As/messages?dir=f")
        #expect(tokenURL.absoluteString == "https://auth.example.org/oauth2/token")
    }

    /// Python's `urllib.parse.quote` of each string of the JSON array on standard input, with nothing kept
    /// safe.
    private static let quoter = """
        import json, sys
        from urllib.parse import quote

        json.dump([quote(value, safe='') for value in json.loads(sys.stdin.buffer.read().decode('utf-8'))], sys.stdout)
        """
}
