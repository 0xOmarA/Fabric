import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Foundation
import Testing

/// The server facts Fabric's guest behaviour rests on, checked against tuwunel once in plain HTTP on a shared tenant
/// (ES 1.4.7, 1.2.7; EI 1.36, T6, T7; docs/TESTING.md rule 7): each test is a few requests and answers, no Fabric runtime
/// and no wait for a long poll. The in-process tests (`GuestUpgradeTests`, `GuestRoomAccessTests`,
/// `GuestOfferedActionsTests` of FabricRuntimeTests) run Fabric against `ServerModel`, which follows these facts.
struct GuestServerInteropTests {
    /// Fabric's upgrade registration exactly as `SignInFlows.upgradeGuest` builds it (`RegisterRequest.guestUpgrade`:
    /// the guest's localpart, a password, the guest's device and `guest_access_token`, no `auth`) is refused by tuwunel
    /// with 400 `M_USER_IN_USE` before any stage (T7), and the guest's token still answers `whoami` as a guest.
    @Test func tuwunelRefusesFabricsUpgradeRegistrationOfTheGuestsLocalpartBeforeAnyStage() async throws {
        // Arrange
        let server = try await GuestServer.make()
        let guest = try await server.guest()
        let request = RegisterRequest.guestUpgrade(
            guestAccessToken: AccessToken(guest.accessToken), username: String(guest.userID.rawValue.dropFirst().prefix { $0 != ":" }),
            password: Passphrase("pw-upgrade-1"), deviceId: guest.deviceID, auth: nil)

        // Act
        let answer = try await server.call(.post, "/_matrix/client/v3/register", query: ["kind": "user"], body: request.jsonValue(), as: nil)
        let whoami = try await server.call(.get, "/_matrix/client/v3/account/whoami", as: guest)

        // Assert
        #expect(answer.outcome == "400 M_USER_IN_USE")
        #expect(answer.json.field("flows") == nil)
        #expect(whoami.json.field("is_guest") == .bool(true))
    }

    /// A member turns a room's `m.room.guest_access` to `forbidden` after a guest joined it: tuwunel accepts the change
    /// and keeps the guest joined (T6; `guest_access.md` asks the server to make the guest leave), as the member's
    /// `/joined_members` and the guest's member event say.
    @Test func tuwunelLeavesAGuestJoinedAfterGuestAccessTurnsForbidden() async throws {
        // Arrange
        let server = try await GuestServer.make()
        let member = try await server.tenant.registerUser(prefix: "host")
        let guest = try await server.guest()
        let room = try await server.createRoom(as: member, inviting: guest.userID)
        let joined = try await server.call(.post, "/_matrix/client/v3/rooms/\(GuestServer.segment(room))/join", body: [:], as: guest)

        // Act
        let change = try await server.call(
            .put, "/_matrix/client/v3/rooms/\(GuestServer.segment(room))/state/m.room.guest_access/", body: ["guest_access": "forbidden"], as: member)
        let members = try await server.call(.get, "/_matrix/client/v3/rooms/\(GuestServer.segment(room))/joined_members", as: member)
        let guestMember = try await server.call(
            .get, "/_matrix/client/v3/rooms/\(GuestServer.segment(room))/state/m.room.member/\(GuestServer.segment(guest.userID.rawValue))", as: member)

        // Assert
        #expect(joined.status == 200)
        #expect(change.status == 200)
        #expect(members.json.field("joined")?.field(guest.userID.rawValue) != nil)
        #expect(guestMember.json.field("membership") == .string("join"))
    }

    /// A since-less `/sync` with a filter (the shape of Fabric's skeleton and bootstrap chunks) carrying
    /// `set_presence=unavailable` is answered and leaves the user `unavailable` at tuwunel after the user set it so with
    /// `PUT /presence`; the same since-less filtered `/sync` with `set_presence=online` makes the user `online`. So
    /// tuwunel honours `set_presence` on such a request, and a chunk must carry the user's choice.
    @Test func tuwunelAppliesSetPresenceOnASinceLessFilteredSync() async throws {
        // Arrange
        let server = try await GuestServer.make()
        let user = try await server.tenant.registerUser(prefix: "presence")
        let status = "/_matrix/client/v3/presence/\(GuestServer.segment(user.userID.rawValue))/status"
        let filter = #"{"room":{"rooms":[],"timeline":{"limit":1}}}"#
        _ = try await server.call(.put, status, body: ["presence": "unavailable"], as: user)

        // Act
        let unavailableSync = try await server.call(
            .get, "/_matrix/client/v3/sync", query: ["filter": filter, "set_presence": "unavailable", "timeout": "0"], as: user)
        let afterUnavailable = try await server.call(.get, status, as: user)
        let onlineSync = try await server.call(.get, "/_matrix/client/v3/sync", query: ["filter": filter, "set_presence": "online", "timeout": "0"], as: user)
        let afterOnline = try await server.call(.get, status, as: user)

        // Assert
        #expect(unavailableSync.status == 200)
        #expect(afterUnavailable.json.field("presence") == .string("unavailable"))
        #expect(onlineSync.status == 200)
        #expect(afterOnline.json.field("presence") == .string("online"))
    }

    /// Every operation the spec's guest list holds for v1.19 (`GuestAccessOracle`, read from the spec checkout), called
    /// with a guest's token on a room the guest joined, is not refused as a guest's (`M_GUEST_ACCESS_FORBIDDEN`) and is
    /// not an authentication failure: tuwunel lets guests use the whole list, so a guest operation Fabric sends never
    /// meets a guest refusal there.
    @Test func tuwunelAcceptsEveryGuestListedOperationForAGuestToken() async throws {
        // Arrange
        let oracle = try GuestAccessOracle(specRoot: HarnessEnvironment.current.specDirectory.deletingLastPathComponent())
        let server = try await GuestServer.make()
        let member = try await server.tenant.registerUser(prefix: "host")
        let guest = try await server.guest()
        let room = try await server.createRoom(as: member, inviting: guest.userID)
        _ = try await server.call(.post, "/_matrix/client/v3/rooms/\(GuestServer.segment(room))/join", body: [:], as: guest)
        let event = try await server.call(
            .put, "/_matrix/client/v3/rooms/\(GuestServer.segment(room))/send/m.room.message/guest-list-1", body: ["msgtype": "m.text", "body": "hi"],
            as: member)
        let eventId = event.json.field("event_id")?.textValue ?? ""
        let calls = GuestListCalls(room: room, event: eventId, guest: guest, server: server.serverName)

        // Act
        var outcomes: [String] = []
        for entry in oracle.entries {
            let call = try calls.call(for: entry)
            let answer = try await server.call(call.method, call.path, query: call.query, body: call.body, as: guest)
            outcomes.append("\(entry.method.rawValue) \(entry.template): \(answer.outcome)")
        }

        // Assert
        #expect(outcomes.count == oracle.entries.count)
        #expect(outcomes.filter { $0.contains("M_GUEST_ACCESS_FORBIDDEN") || $0.contains(": 401") } == [])
    }

    /// A token-less `GET /publicRooms`, as Fabric's coordinator sends a guest's optional-token read (ES 1.2.7), is
    /// refused by tuwunel as it ships with 401 `M_MISSING_TOKEN`, while the same read with the guest's token is
    /// answered: the refusal `GuestWindowCompositionTests` words as the directory hidden from guests is the server's own.
    @Test func tuwunelRefusesATokenlessPublicRoomsReadThatAGuestsTokenGets() async throws {
        // Arrange
        let server = try await GuestServer.make()
        let guest = try await server.guest()

        // Act
        let tokenless = try await server.call(.get, "/_matrix/client/v3/publicRooms", query: ["limit": "30"], as: nil)
        let withToken = try await server.call(.get, "/_matrix/client/v3/publicRooms", query: ["limit": "30"], as: guest)

        // Assert
        #expect(tokenless.outcome == "401 M_MISSING_TOKEN")
        #expect(withToken.status == 200)
    }

    /// On `require_auth_for_profile_requests` (`TokenlessReads.profilesNeedAToken`) tuwunel refuses a token-less
    /// `GET /profile/{userId}` with 401 `M_MISSING_TOKEN` and answers it with a token, while a default tuwunel answers
    /// it without one: the refusal `GuestProfileFallbackCompositionTests` meets with the stored member name.
    @Test func tuwunelThatNeedsATokenForProfilesRefusesATokenlessProfileRead() async throws {
        // Arrange
        let strict = try await GuestServer.make(configuration: ServerConfiguration(guests: .allowed, tokenlessReads: .profilesNeedAToken))
        let open = try await GuestServer.make()
        let strictMember = try await strict.tenant.registerUser(prefix: "host")
        let openMember = try await open.tenant.registerUser(prefix: "host")
        let guest = try await strict.guest()
        let profile = { (user: UserId) in "/_matrix/client/v3/profile/\(GuestServer.segment(user.rawValue))" }

        // Act
        let refused = try await strict.call(.get, profile(strictMember.userID), as: nil)
        let withToken = try await strict.call(.get, profile(strictMember.userID), as: guest)
        let answered = try await open.call(.get, profile(openMember.userID), as: nil)

        // Assert
        #expect(refused.outcome == "401 M_MISSING_TOKEN")
        #expect(withToken.status == 200)
        #expect(answered.status == 200)
    }

    /// On a server serving the legacy media reads (`allow_legacy_media`, `MediaPolicy.legacyReadsAllowed`), a member's
    /// upload is downloaded through `GET /_matrix/media/v3/download/{serverName}/{mediaId}` without a token, byte for
    /// byte (the read a guest below v1.12 uses for a history bundle, EI 1.36); and a guest's `PUT /send` of an
    /// `m.room.redaction` redacting its own message (the route a guest uses from v1.19, ES 1.2.7) is accepted, after
    /// which the member reads the message redacted.
    @Test func tuwunelServesTheLegacyTokenlessDownloadAndAcceptsAGuestsRedactionThroughSend() async throws {
        // Arrange
        let server = try await GuestServer.make(configuration: ServerConfiguration(media: .legacyReadsAllowed, guests: .allowed))
        let member = try await server.tenant.registerUser(prefix: "host")
        let guest = try await server.guest()
        let bytes = Data("a history bundle's ciphertext".utf8)
        let uploaded = try await server.tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/media/v3/upload", upload: RawAdminRequest.Upload(data: bytes, contentType: "application/octet-stream")),
            as: member
        ).requiring(status: 200..<300, path: "upload").document().root.decode(MxcUri.self, at: "content_uri")
        let room = try await server.createRoom(as: member, inviting: guest.userID)
        let segment = GuestServer.segment(room)
        _ = try await server.call(.post, "/_matrix/client/v3/rooms/\(segment)/join", body: [:], as: guest)
        let sent = try await server.call(
            .put, "/_matrix/client/v3/rooms/\(segment)/send/m.room.message/guest-own-1", body: ["msgtype": "m.text", "body": "redact me"], as: guest)
        let target = sent.json.field("event_id")?.textValue ?? ""

        // Act
        let download = try await server.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/media/v3/download/\(uploaded.server.rawValue)/\(uploaded.mediaId)"), as: nil)
        let redaction = try await server.call(
            .put, "/_matrix/client/v3/rooms/\(segment)/send/m.room.redaction/guest-redact-1", body: ["redacts": .string(target)], as: guest)
        let read = try await server.call(.get, "/_matrix/client/v3/rooms/\(segment)/event/\(GuestServer.segment(target))", as: member)

        // Assert
        #expect(download.status == 200)
        #expect(download.body == bytes)
        #expect(redaction.status == 200)
        #expect(read.json.field("content")?.field("body") == nil)
        #expect(read.json.field("unsigned")?.field("redacted_because") != nil)
    }
}

/// A guest tenant of the shared tuwunel with guest registration allowed, called in plain HTTP.
struct GuestServer: Sendable {
    /// The tenant.
    let tenant: TestTenant
    /// The server's name.
    let serverName: String

    /// A tenant of `configuration`, the guests configuration unless a test needs another.
    static func make(configuration: ServerConfiguration = ServerConfiguration(guests: .allowed), test: String = #function) async throws -> GuestServer {
        return GuestServer(tenant: try await ServerFarm.shared.tenant(configuration, test: test), serverName: configuration.serverName)
    }

    /// A new guest, claimed by the tenant.
    func guest() async throws -> TestAccount {
        let answer = try await tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/register", query: ["kind": "guest"], body: [:]), as: nil)
        let json = try JSONDocument.parse(answer.body).root.value()
        guard let user = json.field("user_id")?.textValue, let device = json.field("device_id")?.textValue, let token = json.field("access_token")?.textValue
        else {
            throw GuestServerFailure.noAnswer("register?kind=guest: \(answer.text)")
        }
        let account = TestAccount(userID: try UserId(user), deviceID: try DeviceId(device), accessToken: token, password: "")
        await tenant.claim(account.userID)
        return account
    }

    /// A private room `member` creates, inviting `invitee` (`can_join` guest access by the preset).
    func createRoom(as member: TestAccount, inviting invitee: UserId) async throws -> String {
        let created = try await call(.post, "/_matrix/client/v3/createRoom", body: ["preset": "private_chat", "invite": [.string(invitee.rawValue)]], as: member)
        guard let room = created.json.field("room_id")?.textValue else {
            throw GuestServerFailure.noAnswer("createRoom: \(created.outcome)")
        }
        await tenant.claim(try RoomId(room))
        return room
    }

    /// Sends `method` `path` as `account` (none: no token) and returns the answer.
    func call(
        _ method: FabricTestHarness.HTTPMethod, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, as account: TestAccount?
    ) async throws -> GuestServerAnswer {
        let answer = try await tenant.request(RawAdminRequest(method: method, path: path, query: query, body: body), as: account)
        return GuestServerAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
    }

    /// `text` percent-encoded as one path segment.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

/// A plain-HTTP answer.
struct GuestServerAnswer: Sendable {
    /// The status.
    let status: Int
    /// The JSON body, `null` when it is not JSON.
    let json: JSONValue

    /// `status` and the error code, `"400 M_USER_IN_USE"`, or the status alone.
    var outcome: String {
        guard let code = json.field("errcode")?.textValue else {
            return "\(status)"
        }
        return "\(status) \(code)"
    }
}

/// One concrete request of a guest-list entry.
struct GuestListCall: Sendable {
    /// The method.
    let method: FabricTestHarness.HTTPMethod
    /// The path.
    let path: String
    /// The query.
    let query: [String: String]
    /// The body.
    let body: JSONValue?
}

/// The concrete request of each guest-list entry: the room and event a member made, the guest's own user and device,
/// a media ID the server does not hold.
struct GuestListCalls: Sendable {
    /// The room the guest joined.
    let room: String
    /// A member's event in it.
    let event: String
    /// The guest.
    let guest: TestAccount
    /// The server's name.
    let server: String

    /// The request of `entry`, every template parameter filled.
    func call(for entry: GuestAccessEntry) throws -> GuestListCall {
        let values: [String: String] = [
            "roomId": room, "eventId": event, "eventType": entry.method == .put && entry.template.contains("/send/") ? "m.room.message" : "m.room.guest_access",
            "stateKey": "", "txnId": "guest-list-\(UUID().uuidString.prefix(8))", "userId": guest.userID.rawValue, "keyName": "displayname",
            "deviceId": guest.deviceID.rawValue, "serverName": server, "mediaId": "notheldbythisserver", "fileName": "file.bin",
        ]
        var path = ""
        for segment in entry.template.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.hasPrefix("{"), segment.hasSuffix("}") {
                let name = String(segment.dropFirst().dropLast())
                guard let value = values[name] else {
                    throw GuestServerFailure.noAnswer("no value for \(name) in \(entry.template)")
                }
                path += "/" + GuestServer.segment(value)
            } else if !segment.isEmpty {
                path += "/" + segment
            }
        }
        if entry.template.hasSuffix("{stateKey}") {
            path += "/"
        }
        let method = try Self.method(entry.method)
        return GuestListCall(method: method, path: path, query: Self.query(for: entry, room: room), body: Self.body(for: entry, method: method))
    }

    /// The query an entry needs: a room for the preview `/events`, no long poll for `/sync` and `/events`, a size for
    /// thumbnails, a direction for `/messages`.
    static func query(for entry: GuestAccessEntry, room: String) -> [String: String] {
        switch entry.template {
        case let template where template.hasSuffix("/events"): ["room_id": room, "timeout": "0"]
        case let template where template.hasSuffix("/sync"): ["timeout": "0"]
        case let template where template.contains("/thumbnail/"): ["width": "32", "height": "32", "method": "scale"]
        case let template where template.hasSuffix("/messages"): ["dir": "b", "limit": "1"]
        default: [:]
        }
    }

    /// The body a writing entry sends.
    static func body(for entry: GuestAccessEntry, method: FabricTestHarness.HTTPMethod) -> JSONValue? {
        switch method {
        case .get, .delete: return nil
        case .post, .put: break
        }
        let template = entry.template
        if template.hasSuffix("/send/{eventType}/{txnId}") {
            return ["msgtype": "m.text", "body": "from the guest list"]
        }
        if template.contains("/state/") {
            return ["guest_access": "can_join"]
        }
        if template.contains("/sendToDevice/") {
            return ["messages": [:]]
        }
        if template.hasSuffix("/keys/query") {
            return ["device_keys": [:]]
        }
        if template.hasSuffix("/keys/claim") {
            return ["one_time_keys": [:]]
        }
        if template.contains("/profile/") {
            return ["displayname": "Guest list"]
        }
        if template.contains("/devices/") {
            return ["display_name": "Guest list"]
        }
        return [:]
    }

    /// The harness's method of an entry's.
    static func method(_ method: FabricAPI.HTTPMethod) throws -> FabricTestHarness.HTTPMethod {
        switch method {
        case .get: .get
        case .put: .put
        case .post: .post
        case .delete: .delete
        }
    }
}

/// Why a guest server step could not go on.
enum GuestServerFailure: Error {
    /// tuwunel answered without what the step needs.
    case noAnswer(String)
}
