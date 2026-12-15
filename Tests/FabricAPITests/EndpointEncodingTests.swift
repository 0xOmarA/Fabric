import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// How endpoints render their paths, queries and bodies as request bytes.
struct EndpointEncodingTests {
    /// Some homeservers return an empty URL after a picture is cleared. A refresh must still deliver the
    /// rest of the profile and remove the old photo, without accepting malformed non-empty media references.
    @Test func aClearedPhotoDoesNotLoseTheProfile() throws {
        // Arrange
        let body = #"{"avatar_url":"","displayname":"Sam R. Evans","m.tz":"Asia/Qatar"}"#
        let invalid = #"{"avatar_url":"not-a-media-address"}"#
        let photo = try MxcUri("mxc://example.org/old")
        let valid = GetUserProfileResponse(avatarUrl: photo).jsonValue().encoded()

        // Act
        let cleared = try JSONDocument.parse(Data(body.utf8)).root.decode(GetUserProfileResponse.self)
        let previous = try JSONDocument.parse(Data(valid)).root.decode(GetUserProfileResponse.self)

        // Assert
        #expect(cleared.avatarUrl == nil)
        #expect(cleared.displayname == "Sam R. Evans")
        #expect(cleared.mTz == "Asia/Qatar")
        #expect(previous.avatarUrl == photo)
        #expect(throws: JSONDecodingError.self) {
            try JSONDocument.parse(Data(invalid.utf8)).root.decode(GetUserProfileResponse.self)
        }
    }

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
    /// `GET /mutual_rooms` (`mutual_rooms.yaml`) names the other user in `user_id` and, for a later page, the previous
    /// page's `next_batch` in `from`; the first page carries no `from` (R045).
    @Test func mutualRoomsQueryCarriesUserIdAndFrom() throws {
        // Arrange
        let user = try UserId("@bob:example.org")

        // Act
        let first = GetMutualRooms(userId: user, from: nil).target
        let next = GetMutualRooms(userId: user, from: "p2 ~/x").target

        // Assert
        #expect(first == "/_matrix/client/v1/mutual_rooms?user_id=%40bob%3Aexample.org")
        #expect(next == "/_matrix/client/v1/mutual_rooms?user_id=%40bob%3Aexample.org&from=p2%20~%2Fx")
    }

    @Test func trailingEmptySegmentRendersTrailingSlash() {
        // Arrange
        let request = GetPushRules()

        // Act
        let target = request.target

        // Assert
        #expect(target == "/_matrix/client/v3/pushrules/")
    }

    /// Array parameters repeat their name, in the order given.
    @Test func arrayQueryParametersRepeatTheirName() throws {
        // Arrange
        let join = JoinRoom(
            roomIdOrAlias: try RoomOrAlias("#room:example.org"), servers: .via([try ServerName("a.example"), try ServerName("b.example:8448")]))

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

    /// Every `POST` and `PUT` of the specification sends a body: a JSON object, a form or a staged file. Only
    /// `logout` and `logout_all` send none, the exceptions client-server-api/_index.md:31-43 lists besides the
    /// uploads; an operation the spec gives no `requestBody` (`forgetRoom`, `createContent`) still sends `{}`.
    @Test func postAndPutWithoutSpecBodySendAnEmptyJSONObject() {
        // Arrange
        let writes = EndpointCatalog.specEndpoints.filter { $0.method == .post || $0.method == .put }

        // Act
        let bodiless = writes.map { $0.operation }.filter { EndpointCatalog.bodyKind(of: $0) == .none }

        // Assert
        #expect(writes.count > 60, "only \(writes.count) writes were found")
        #expect(bodiless.sorted { $0.rawValue < $1.rawValue } == [.logout, .logoutAll])
        #expect(EndpointCatalog.bodyKind(of: .forgetRoom) == .json)
        #expect(EndpointCatalog.bodyKind(of: .createContent) == .json)
        #expect(EndpointCatalog.bodyKind(of: .uploadContent) == .file)
    }

    /// The catalog's body kind of an operation is the kind its endpoint type sends, for each kind of body:
    /// the empty objects of `forgetRoom` and `createContent`, a modelled JSON body, a staged file, a form and
    /// the bodiless logout pair and reads.
    @Test func catalogBodyKindIsTheBodyTheEndpointSends() throws {
        // Arrange
        let file = StagedFile(url: URL(filePath: "/staged/staged-1"), byteCount: 4, contentType: "image/png")
        let token = OAuthToken(
            endpoint: try EndpointURL("https://auth.example.org/oauth2/token"),
            request: OAuthTokenRequest(clientId: "client", grant: .refreshToken(RefreshToken("r1"))))
        let samples: [any Endpoint] = [
            ForgetRoom(roomId: try RoomId("!r:s")), CreateContent(), JoinRoomById(roomId: try RoomId("!r:s")),
            UploadContent(file: file), token, Logout(), LogoutAll(), GetVersions(),
        ]

        // Act
        let mismatches = samples.filter { Self.bodyKindDisagrees($0) }.map { "\(type(of: $0).operation)" }

        // Assert
        #expect(mismatches.isEmpty, "\(mismatches)")
        #expect(Set(samples.map { $0.body.kind }) == Set(RequestBodyKind.allCases))
    }

    /// `forgetRoom`, which the spec gives no request body, sends exactly the bytes `{}` as
    /// `application/json`.
    @Test func forgetRoomSendsAnEmptyObject() throws {
        // Arrange
        let forget = ForgetRoom(roomId: try RoomId("!r:s"))

        // Act
        let body = forget.body

        // Assert
        guard case .json(let encoded) = body else {
            Issue.record("forgetRoom sends \(body), not JSON")
            return
        }
        #expect(String(decoding: encoded.bytes, as: UTF8.self) == "{}")
        #expect(body.contentType == .header("application/json"))
        #expect(CreateContent().body == body)
    }

    /// Whether the catalog names another body kind than the one `endpoint` sends.
    private static func bodyKindDisagrees(_ endpoint: some Endpoint) -> Bool {
        EndpointCatalog.bodyKind(of: type(of: endpoint).operation) != endpoint.body.kind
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
