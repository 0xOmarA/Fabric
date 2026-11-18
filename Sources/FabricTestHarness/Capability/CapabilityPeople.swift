package import FabricCore
package import FabricJSON
internal import Foundation

/// What a capability test of people and accounts reads at tuwunel (PLAN W15.2): profiles, member events, the user
/// directory, tuwunel's own message search, presence, media, devices and access tokens, each as the server serves them
/// to an account, straight at tuwunel and never through Fabric's code, so the oracle shares none of the subject's bugs.
///
/// ```swift
/// let profile = try await server.profile(of: bob.user, as: alice)
/// let found = try await server.searchMessages(for: "ferry", as: alice)
/// ```
extension CapabilityServer {
    /// `user`'s global profile as tuwunel serves it to `reader` (`GET /profile/{userId}`).
    package func profile(of user: UserId, as reader: TestAccount) async throws(HarnessFailure) -> CapabilityProfile {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(user.rawValue))"
        let root = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the profile") { () throws(JSONDecodingError) in
            CapabilityProfile(
                user: user, displayName: try root.decodeIfPresent(String.self, at: "displayname"), avatar: try root.decodeIfPresent(String.self, at: "avatar_url"))
        }
    }

    /// Sets `account`'s display name straight at tuwunel, as another client of the same person does.
    package func setDisplayName(_ name: String, of account: TestAccount) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(account.userID.rawValue))/displayname"
        _ = try await tenant.request(RawAdminRequest(method: .put, path: path, body: ["displayname": .string(name)]), as: account)
            .requiring(status: 200..<300, path: path)
    }

    /// Sets `account`'s photo to `uri` (an `mxc://` URI) straight at the server, as another device of the same person
    /// does (`PUT /profile/{userId}/avatar_url`).
    package func setAvatar(_ uri: String, of account: TestAccount) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(account.userID.rawValue))/avatar_url"
        _ = try await tenant.request(RawAdminRequest(method: .put, path: path, body: ["avatar_url": .string(uri)]), as: account)
            .requiring(status: 200..<300, path: path)
    }

    /// Sets `account`'s profile field `field` to `value` straight at the server, as another device of the same person does
    /// (`PUT /profile/{userId}/{keyName}`, v1.16), or removes it when `value` is nil (`DELETE`).
    package func setProfileField(_ field: String, to value: String?, of account: TestAccount) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(account.userID.rawValue))/\(Self.escaped(field))"
        let request =
            if let value {
                RawAdminRequest(method: .put, path: path, body: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(field), value: .string(value))])))
            } else {
                RawAdminRequest(method: .delete, path: path)
            }
        _ = try await tenant.request(request, as: account).requiring(status: 200..<300, path: path)
    }

    /// `user`'s `m.room.member` state in `room` as tuwunel serves it to `reader`, a member.
    package func member(_ user: UserId, in room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> CapabilityMember {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/state/m.room.member/\(Self.escaped(user.rawValue))"
        let root = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the member state") { () throws(JSONDecodingError) in
            CapabilityMember(
                user: user, membership: try root.decode(String.self, at: "membership"), displayName: try root.decodeIfPresent(String.self, at: "displayname"),
                avatar: try root.decodeIfPresent(String.self, at: "avatar_url"))
        }
    }

    /// Returns once `reader`, a member of `room`, is served `user`'s `m.room.member` state with `avatar` as its photo. A
    /// server may write a new profile photo into the member events after it answered the profile write (Synapse does it
    /// in the background), and an app hears of it only from a `/sync` that asks after the server wrote it: a test that
    /// changed the photo waits here, on the server's own word, before it lets the app's parked long poll ask again (the
    /// next `CapabilityApp.settle`). Each step reads the member state, then waits on the reader's own event stream (a
    /// `/sync` from the last position, which the server answers as soon as anything new reaches the reader, or after
    /// 5 s with nothing); after `steps` steps without the photo it fails, so a server that never writes it ends the test.
    package func untilMember(
        _ user: UserId, in room: RoomId, as reader: TestAccount, hasAvatar avatar: String, steps: Int = 30
    ) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/sync"
        var since: String?
        for _ in 0..<steps {
            if try await member(user, in: room, as: reader).avatar == avatar {
                return
            }
            var query = ["timeout": since == nil ? "0" : "5000"]
            if let since {
                query["since"] = since
            }
            let root = try await tenant.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
                .requiring(status: 200..<300, path: path).document().root
            since = try Self.decoded("the sync answer") { () throws(JSONDecodingError) in try root.decode(String.self, at: "next_batch") }
        }
        if try await member(user, in: room, as: reader).avatar == avatar {
            return
        }
        throw .timedOut(what: "\(user.rawValue)'s member event in \(room.rawValue) with the photo \(avatar)")
    }

    /// The events tuwunel's own `POST /search` finds for `term` in the rooms of `reader`: what a user of another client
    /// finds on the server.
    package func searchMessages(for term: String, as reader: TestAccount) async throws(HarnessFailure) -> Set<EventId> {
        let path = "/_matrix/client/v3/search"
        let body: JSONValue = ["search_categories": ["room_events": ["search_term": .string(term)]]]
        let root = try await tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: reader).requiring(status: 200..<300, path: path)
            .document().root
        return try Self.decoded("the search answer") { () throws(JSONDecodingError) in
            let results = try root.member("search_categories").member("room_events")["results"]?.elements() ?? []
            return Set(try results.map { result throws(JSONDecodingError) in try result.member("result").decode(EventId.self, at: "event_id") })
        }
    }

    /// The people tuwunel's user directory lists for `term` to `reader` (`POST /user_directory/search`).
    package func directory(matching term: String, as reader: TestAccount) async throws(HarnessFailure) -> [CapabilityProfile] {
        let path = "/_matrix/client/v3/user_directory/search"
        let body: JSONValue = ["search_term": .string(term), "limit": 20]
        let root = try await tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: reader).requiring(status: 200..<300, path: path)
            .document().root
        return try Self.decoded("the user directory answer") { () throws(JSONDecodingError) in
            try root.member("results").elements().map { person throws(JSONDecodingError) in
                CapabilityProfile(
                    user: try person.decode(UserId.self, at: "user_id"), displayName: try person.decodeIfPresent(String.self, at: "display_name"),
                    avatar: try person.decodeIfPresent(String.self, at: "avatar_url"))
            }
        }
    }

    /// `user`'s presence as tuwunel serves it to `reader` (`GET /presence/{userId}/status`).
    package func presence(of user: UserId, as reader: TestAccount) async throws(HarnessFailure) -> CapabilityPresence {
        let path = "/_matrix/client/v3/presence/\(Self.escaped(user.rawValue))/status"
        let root = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the presence") { () throws(JSONDecodingError) in
            CapabilityPresence(presence: try root.decode(String.self, at: "presence"), statusMessage: try root.decodeIfPresent(String.self, at: "status_msg"))
        }
    }

    /// Sets `account`'s presence and status message straight at tuwunel, as another client of the same person does.
    package func setPresence(_ presence: String, status: String, of account: TestAccount) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/presence/\(Self.escaped(account.userID.rawValue))/status"
        let body: JSONValue = ["presence": .string(presence), "status_msg": .string(status)]
        _ = try await tenant.request(RawAdminRequest(method: .put, path: path, body: body), as: account).requiring(status: 200..<300, path: path)
    }

    /// The media `uri` (an `mxc://` URI) names, as tuwunel serves it to `reader` (`GET /_matrix/client/v1/media/download`):
    /// the response, whatever its status.
    package func download(_ uri: String, as reader: TestAccount) async throws(HarnessFailure) -> RawJSONResponse {
        guard uri.hasPrefix("mxc://") else {
            throw .malformed(what: "a media URI", reason: uri)
        }
        let parts = uri.dropFirst("mxc://".count).split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            throw .malformed(what: "a media URI", reason: uri)
        }
        let path = "/_matrix/client/v1/media/download/\(parts[0])/\(parts[1])"
        return try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader)
    }

    /// The devices tuwunel lists to `account` (`GET /devices` with the account's own token).
    package func devices(of account: TestAccount) async throws(HarnessFailure) -> Set<DeviceId> {
        let path = "/_matrix/client/v3/devices"
        let root = try await tenant.request(RawAdminRequest(method: .get, path: path), as: account).requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the devices answer") { () throws(JSONDecodingError) in
            Set(try root.member("devices").elements().map { device throws(JSONDecodingError) in try device.decode(DeviceId.self, at: "device_id") })
        }
    }

    /// The profile field `field` of `user` as tuwunel serves it to `reader` (`GET /profile/{userId}/{keyName}`, v1.16): its
    /// string value, nil while the profile has no such field.
    package func profileField(_ field: String, of user: UserId, as reader: TestAccount) async throws(HarnessFailure) -> String? {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(user.rawValue))/\(Self.escaped(field))"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader)
        guard response.status != 404 else {
            return nil
        }
        let root = try response.requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the profile field") { () throws(JSONDecodingError) in try root.decodeIfPresent(String.self, at: JSONKey(field)) }
    }

    /// The email addresses and phone numbers tuwunel lists for `account` (`GET /account/3pid`), as `medium:address`.
    package func contacts(of account: TestAccount) async throws(HarnessFailure) -> [String] {
        let path = "/_matrix/client/v3/account/3pid"
        let root = try await tenant.request(RawAdminRequest(method: .get, path: path), as: account).requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the 3pid answer") { () throws(JSONDecodingError) in
            try (root["threepids"]?.elements() ?? []).map { entry throws(JSONDecodingError) in
                "\(try entry.decode(String.self, at: "medium")):\(try entry.decode(String.self, at: "address"))"
            }
        }
    }

    /// Whether tuwunel signs `user` in with `password` (`POST /login`, the password type, a device of its own).
    package func acceptsPassword(_ password: String, of user: UserId) async throws(HarnessFailure) -> Bool {
        let path = "/_matrix/client/v3/login"
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.rawValue)], "password": .string(password),
        ]
        let response = try await HarnessHTTP(baseURL: tenant.serverURL).send(RawAdminRequest(method: .post, path: path, body: body), bearer: nil)
        return (200..<300).contains(response.status)
    }

    /// The access tokens the requests through `listener` (an app's, `openListener()`) carried so far, in the order they
    /// first appeared: the tokens that app's composition signed in with.
    package func tokensSeen(through listener: FaultProxy) async throws(HarnessFailure) -> [String] {
        var tokens: [String] = []
        for entry in try await listener.log() {
            if let token = entry.accessToken, !tokens.contains(token) {
                tokens.append(token)
            }
        }
        return tokens
    }

    /// What tuwunel answers a password `POST /login` of `user` with `password`: whether the account still signs in (a
    /// deactivated one is refused `M_USER_DEACTIVATED`). A login that succeeds makes a device, which it signs out again.
    package func passwordLogin(of user: UserId, password: String) async throws(HarnessFailure) -> CapabilityTokenStanding {
        let path = "/_matrix/client/v3/login"
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.rawValue)], "password": .string(password),
        ]
        let http = HarnessHTTP(baseURL: tenant.serverURL)
        let response = try await http.send(RawAdminRequest(method: .post, path: path, body: body))
        guard (200..<300).contains(response.status) else {
            let errcode = try? response.document().root.decodeIfPresent(String.self, at: "errcode")
            return .refused(status: response.status, errcode: errcode ?? nil)
        }
        let root = try response.document().root
        let token = try Self.decoded("the login answer") { () throws(JSONDecodingError) in try root.decode(String.self, at: "access_token") }
        _ = try await http.send(RawAdminRequest(method: .post, path: "/_matrix/client/v3/logout"), bearer: token)
        return .valid
    }

    /// What tuwunel answers `GET /account/whoami` with `token`: whether the token still signs anyone in.
    package func whoami(token: String) async throws(HarnessFailure) -> CapabilityTokenStanding {
        let path = "/_matrix/client/v3/account/whoami"
        let response = try await HarnessHTTP(baseURL: tenant.serverURL).send(RawAdminRequest(method: .get, path: path), bearer: token)
        if (200..<300).contains(response.status) {
            return .valid
        }
        let errcode = try? response.document().root.decodeIfPresent(String.self, at: "errcode")
        return .refused(status: response.status, errcode: errcode ?? nil)
    }
}

extension CapabilityServer {
    /// `text` parsed as one JSON document, a parse error becoming the harness's malformed answer naming `what`.
    static func parsed(_ text: String, what: String) throws(HarnessFailure) -> JSONDocument {
        do {
            return try JSONDocument.parse(Data(text.utf8))
        } catch {
            throw .malformed(what: what, reason: "\(error) in \(text.prefix(200))")
        }
    }
}

extension CapabilityCounterpart {
    /// Sends one request through nio's own HTTP client with nio's access token, as this person's client does: what
    /// tuwunel answered.
    package func request(_ method: HTTPMethod, _ path: String, body: JSONValue = nil) async throws(HarnessFailure) -> CapabilityNioAnswer {
        let result = try await nio.peer.send("raw_request", ["method": .string(method.rawValue), "path": .string(path), "body": body])
        return try CapabilityServer.decoded("nio's raw answer") { () throws(JSONDecodingError) in
            CapabilityNioAnswer(status: Int(try result.member("status").int64()), body: try result.decode(String.self, at: "body"))
        }
    }

    /// Sets this person's display name from nio (`PUT /profile/{userId}/displayname`).
    package func setDisplayName(_ name: String) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/profile/\(CapabilityServer.escaped(user.rawValue))/displayname"
        try await request(.put, path, body: ["displayname": .string(name)]).requiring(path: path)
    }

    /// Sets this person's avatar from nio (`PUT /profile/{userId}/avatar_url`) to `uri`, an `mxc://` URI.
    package func setAvatar(_ uri: String) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/profile/\(CapabilityServer.escaped(user.rawValue))/avatar_url"
        try await request(.put, path, body: ["avatar_url": .string(uri)]).requiring(path: path)
    }

    /// Creates a public room named `name` from nio, which lists this person in tuwunel's user directory for everyone.
    @discardableResult
    package func createPublicRoom(named name: String) async throws(HarnessFailure) -> RoomId {
        let path = "/_matrix/client/v3/createRoom"
        let answer = try await request(.post, path, body: ["name": .string(name), "preset": "public_chat"]).requiring(path: path)
        return try answer.json { root throws(JSONDecodingError) in try root.decode(RoomId.self, at: "room_id") }
    }

    /// `user`'s presence as nio's client reads it (`GET /presence/{userId}/status` with nio's token).
    package func presence(of user: UserId) async throws(HarnessFailure) -> CapabilityPresence {
        let path = "/_matrix/client/v3/presence/\(CapabilityServer.escaped(user.rawValue))/status"
        let answer = try await request(.get, path).requiring(path: path)
        return try answer.json { root throws(JSONDecodingError) in
            CapabilityPresence(presence: try root.decode(String.self, at: "presence"), statusMessage: try root.decodeIfPresent(String.self, at: "status_msg"))
        }
    }

    /// Syncs once without waiting and returns every `m.room.member` event of `user` in `room` that nio has received so
    /// far, oldest first, with the profile it carries.
    package func memberEvents(of user: UserId, in room: RoomId) async throws(HarnessFailure) -> [CapabilityMember] {
        try await nio.syncOnce()
        var members: [CapabilityMember] = []
        for event in nio.peer.events(named: "room_event") {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue, let source = data["source"],
                (try? source.decode(String.self, at: "type")) == "m.room.member", (try? source.decode(String.self, at: "state_key")) == user.rawValue
            else {
                continue
            }
            members.append(
                try CapabilityServer.decoded("nio's member event") { () throws(JSONDecodingError) in
                    let content = try source.member("content")
                    return CapabilityMember(
                        user: user, membership: try content.decode(String.self, at: "membership"),
                        displayName: try content.decodeIfPresent(String.self, at: "displayname"), avatar: try content.decodeIfPresent(String.self, at: "avatar_url"))
                })
        }
        return members
    }

    /// The rooms nio's next sync lists as invitations: what this person's client offers to join.
    package func invitations() async throws(HarnessFailure) -> Set<String> {
        Set(try await nio.syncOnce().invited)
    }

    /// The devices of `user` whose keys this person's client gets from a key query (`POST /keys/query` through nio):
    /// the devices it would encrypt for.
    package func keyedDevices(of user: UserId) async throws(HarnessFailure) -> Set<String> {
        let path = "/_matrix/client/v3/keys/query"
        let query = #"{"device_keys":{"\#(user.rawValue)":[]}}"#
        let document = try CapabilityServer.parsed(query, what: "the key query")
        let body = try CapabilityServer.decoded("the key query") { () throws(JSONDecodingError) in try document.root.value() }
        let answer = try await request(.post, path, body: body).requiring(path: path)
        return try answer.json { root throws(JSONDecodingError) in
            let users = try root.member("device_keys").members()
            guard let devices = users.first(where: { $0.key.rawValue == user.rawValue })?.value else {
                return []
            }
            return Set(try devices.members().map(\.key.rawValue))
        }
    }
}

/// A person's profile as tuwunel serves it: the global profile, or one entry of the user directory.
package struct CapabilityProfile: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their display name, when they have one.
    package let displayName: String?
    /// Their avatar's `mxc://` URI, when they have one.
    package let avatar: String?

    /// A profile from its parts.
    package init(user: UserId, displayName: String?, avatar: String?) {
        self.user = user
        self.displayName = displayName
        self.avatar = avatar
    }
}

/// A person's `m.room.member` event content in one room, as tuwunel serves it or nio received it.
package struct CapabilityMember: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// `join`, `invite`, `leave`, `ban` or `knock`.
    package let membership: String
    /// The display name the event carries.
    package let displayName: String?
    /// The avatar the event carries.
    package let avatar: String?

    /// A member from its parts.
    package init(user: UserId, membership: String, displayName: String?, avatar: String?) {
        self.user = user
        self.membership = membership
        self.displayName = displayName
        self.avatar = avatar
    }
}

/// A person's presence as tuwunel serves it.
package struct CapabilityPresence: Sendable, Equatable {
    /// `online`, `unavailable` or `offline`.
    package let presence: String
    /// The status message, when one is set.
    package let statusMessage: String?

    /// A presence from its parts.
    package init(presence: String, statusMessage: String?) {
        self.presence = presence
        self.statusMessage = statusMessage
    }
}

/// What tuwunel says of an access token.
package enum CapabilityTokenStanding: Sendable, Equatable {
    /// It signs in.
    case valid
    /// It was refused with this status and error code.
    case refused(status: Int, errcode: String?)
}

/// What tuwunel answered one request nio sent.
package struct CapabilityNioAnswer: Sendable, Equatable {
    /// The HTTP status.
    package let status: Int
    /// The body as text.
    package let body: String

    /// The answer itself when tuwunel accepted the request, else the failure naming `path`.
    @discardableResult
    package func requiring(path: String) throws(HarnessFailure) -> CapabilityNioAnswer {
        guard (200..<300).contains(status) else {
            throw .unexpectedStatus(status: status, path: path, body: String(body.prefix(500)))
        }
        return self
    }

    /// The body parsed as JSON and read by `read`.
    func json<Value>(_ read: (JSONView) throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        let document = try CapabilityServer.parsed(body, what: "nio's answer body")
        return try CapabilityServer.decoded("nio's answer body") { () throws(JSONDecodingError) in try read(document.root) }
    }
}
