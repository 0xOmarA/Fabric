internal import FabricAPI
package import FabricCore
package import FabricJSON
internal import Synchronization

/// The routes the design corpus scripts beyond `ServerModel` (DESIGN.md 5.2, W14.17): what a client reads to find and
/// sign in to a server (`.well-known`, which a tenant leaves unconfigured, `/versions`, the login flows, `/login` with a
/// password), the server facts a signed-in client reads in the background (capabilities, the media configuration,
/// filters, profiles with their photos, the key backup's absence, TURN), each person's push rules with their writes
/// (`DesignPushRules`) and the media the corpus's people uploaded (`DesignMedia`), each answered as tuwunel answers the
/// same request. Room tags (rows 10 and 19) are the model's own routes (`TagRoutes.swift`, CR-W13-167), which write the
/// room's `m.tag` account data into `/sync` as tuwunel does. `designCorpusScriptsMatchTuwunel`
/// (FabricInteropTests) sends each request to a ServerFarm tenant and to these routes and compares the answers' shapes,
/// so a scripted answer that drifts from the server's fails there.
///
/// People sign in with the password the corpus registered them with (`register(_:password:displayName:)`): `/login`
/// adds a device to the model's account, as tuwunel's password login does, and answers its token.
///
/// The room directory (rows 14 and 18) and link previews (row 6) are the corpus's own lists: `publish(_:)` lists a room
/// in the directory and `preview(_:as:)` gives a URL its OpenGraph answer; a search or a URL the corpus did not list
/// is answered as tuwunel answers it.
///
/// The routes keep their own state behind a lock taken after the server's (they run inside its critical section) and
/// never call the server.
package final class DesignRoutes: Sendable {
    /// The server name.
    package let serverName: String
    /// The model the logins add devices to.
    private let model: ServerModel
    /// The registered people.
    private let people = Mutex<[String: DesignPerson]>([:])
    /// The user each issued token signs in as, by token text: the first devices `register` made and the devices logins
    /// added, so a signed-in read the routes answer per account (the push rules) knows whose it is.
    private let tokens = Mutex<[String: String]>([:])
    /// The devices Fabric signed in (a password or login-token login, or the OAuth server's tokens), by user ID, oldest
    /// first, each with its latest token: Fabric's own devices, which the corpus holds the syncs of for row 19's catch-up.
    private let loggedIn = Mutex<[String: [ModelAccount]]>([:])
    /// The rooms listed in the directory, in listing order.
    private let directory = Mutex<[DirectoryEntry]>([])
    /// The OpenGraph answers, by URL.
    private let previews = Mutex<[String: JSONValue]>([:])
    /// The presence `GET /presence/{userId}/status` answers, by user ID: the scene's people's states (`setPresence`).
    private let presence = Mutex<[String: String]>([:])
    /// The time zone each person shares in their profile (`m.tz`), by user ID.
    private let timeZones = Mutex<[String: String]>([:])
    /// The world's media: what the corpus's people uploaded, served on the authenticated media routes.
    package let media: DesignMedia
    /// Each person's push rules, which Fabric's notification settings read and write.
    private let pushRules = DesignPushRules()
    /// How people sign in, and what single sign-on and the OAuth server issued (row 21).
    private let signIn: DesignSignIn

    /// The token the model's registration-token stage takes, which the validity check answers for.
    private let registrationToken: String

    /// The routes for `serverName`, added to `server` after the model's own: `MemoryHomeserver` asks its routes in the
    /// order they were added, so the model answers every request it serves and these routes answer what it passes (a
    /// `/sync` with `timeout=0` the model has nothing for, and every path the model does not serve). `registrationToken`
    /// is the one `model` was made with.
    package init(server: MemoryHomeserver, model: ServerModel, serverName: String, registrationToken: String = "model-registration-token") {
        self.serverName = serverName
        self.registrationToken = registrationToken
        self.model = model
        media = DesignMedia(serverName: serverName)
        signIn = DesignSignIn(serverName: serverName)
        let caller: @Sendable (ServerRequest) -> String? = { [self] request in user(of: request) }
        for route in routes() + media.routes() + pushRules.routes(user: caller) {
            server.addRoute(route)
        }
    }

    /// Routes for `server` holding a copy of these routes' state as it stands now, added after `model`'s: the people with
    /// their passwords, names and photos, the tokens and the devices Fabric signed in, the directory, the previews, the
    /// presence answers, the media, each person's push rules and the sign-in book (DESIGN.md 5.2, `DesignCorpusTemplate`).
    /// `server` is a fork of this world's server and `model` a fork of its model onto `server`, so a fork answers as this
    /// world did when it was taken. Every value is copied, so nothing done to one world later shows in the other.
    package func fork(onto server: MemoryHomeserver, model: ServerModel) -> DesignRoutes {
        let fork = DesignRoutes(server: server, model: model, serverName: serverName, registrationToken: registrationToken)
        let people = people.withLock { $0 }
        let tokens = tokens.withLock { $0 }
        let loggedIn = loggedIn.withLock { $0 }
        let directory = directory.withLock { $0 }
        let previews = previews.withLock { $0 }
        let presence = presence.withLock { $0 }
        fork.people.withLock { $0 = people }
        fork.tokens.withLock { $0 = tokens }
        fork.loggedIn.withLock { $0 = loggedIn }
        fork.directory.withLock { $0 = directory }
        fork.previews.withLock { $0 = previews }
        fork.presence.withLock { $0 = presence }
        media.copy(into: fork.media)
        pushRules.copy(into: fork.pushRules)
        signIn.copy(into: fork.signIn)
        return fork
    }

    /// Registers `localpart` on the model with a first device, signs it in with `password` from now on and shows it as
    /// `displayName`; returns its first device's account, which the person's peer uses.
    package func register(_ localpart: String, password: String, displayName: String) throws(ServerModelError) -> ModelAccount {
        let account = try model.registerUser(localpart)
        people.withLock { $0[localpart] = DesignPerson(account: account, password: password, displayName: displayName, avatar: nil) }
        tokens.withLock { $0[account.accessToken.revealForAuthorizationHeader()] = account.userId.rawValue }
        return account
    }

    /// The devices Fabric signed `user` in on, oldest first.
    package func loggedInDevices(of user: UserId) -> [ModelAccount] {
        loggedIn.withLock { $0[user.rawValue] ?? [] }
    }

    /// Offers `method` for signing in from now on (row 21's scenes): the login flows and the OAuth server metadata answer
    /// it.
    package func offer(_ method: DesignSignInMethod) {
        signIn.offer(method)
    }

    /// A login token for `user`, as single sign-on's provider hands one to the browser's callback.
    package func issueLoginToken(for user: UserId) -> String {
        signIn.issueLoginToken(for: user)
    }

    /// An authorisation code for `user` on the device `scope` names, as the OAuth server's authorisation page hands one
    /// to the browser's callback; nil when the scope names no device.
    package func authorize(_ user: UserId, scope: String) -> String? {
        signIn.authorize(user, scope: scope)
    }

    /// Lists `entry` in the room directory.
    package func publish(_ entry: DirectoryEntry) {
        directory.withLock { $0.append(entry) }
    }

    /// Whether the directory lists `room`.
    package func isListed(_ room: RoomId) -> Bool {
        directory.withLock { $0.contains { $0.room == room } }
    }

    /// Answers a preview of `url` with `openGraph` (an object of `og:` members, as a server reads them from the page).
    package func preview(_ url: String, as openGraph: JSONValue) {
        previews.withLock { $0[url] = openGraph }
    }

    /// Answers `GET /presence/{user}/status` with `state` ("online", "unavailable", "offline"), as a server with presence
    /// on answers it; a user given no state is answered as before (the request passes to the model).
    package func setPresence(_ user: String, _ state: String) {
        presence.withLock { $0[user] = state }
    }

    /// The user whose token signed `request`, if the routes issued it.
    private func user(of request: ServerRequest) -> String? {
        guard case .bearer(let token) = request.caller else {
            return nil
        }
        return tokens.withLock { $0[token.revealForAuthorizationHeader()] }
    }

    /// `user`'s push rules as the push-rule API has left them: what a server holds as the user's `m.push_rules` account
    /// data and sends in `/sync` after a change. The routes cannot write the model's account data from inside the
    /// server's critical section, so the corpus publishes this through the model's account-data route once Fabric's
    /// write is answered (`DesignCorpus.publishPushRules(of:)`).
    package func currentPushRules(of user: UserId) -> JSONValue {
        pushRules.rules(of: user.rawValue)
    }

    /// The display name `user` was registered with.
    package func displayName(of user: UserId) -> String? {
        people.withLock { people in people.values.first { $0.account.userId == user }?.displayName }
    }

    /// Gives `user` the profile photo at `url` (an `mxc://` URI of `media`), as a profile change sets it; profile reads
    /// answer it from now on.
    package func setAvatar(of user: UserId, to url: String) {
        people.withLock { people in
            guard let key = people.first(where: { $0.value.account.userId == user })?.key, let person = people[key] else {
                return
            }
            people[key] = DesignPerson(account: person.account, password: person.password, displayName: person.displayName, avatar: url)
        }
    }

    /// Gives `user` the display name `name`, as a profile change sets it; profile reads answer it from now on (the
    /// replica scenes sign Fabric's account in under the name the reference capture's own account has).
    package func rename(_ user: UserId, to name: String) {
        people.withLock { people in
            guard let key = people.first(where: { $0.value.account.userId == user })?.key, let person = people[key] else {
                return
            }
            people[key] = DesignPerson(account: person.account, password: person.password, displayName: name, avatar: person.avatar)
        }
    }

    /// Shares the time zone `zone` (an IANA name) in `user`'s profile, as setting `m.tz` does; profile reads answer it
    /// from now on.
    package func setTimeZone(of user: UserId, to zone: String) {
        timeZones.withLock { $0[user.rawValue] = zone }
    }

    /// The profile photo `user` has, if any.
    package func avatar(of user: UserId) -> String? {
        people.withLock { people in people.values.first { $0.account.userId == user }?.avatar }
    }

    /// The `/versions` answer: the spec versions tuwunel lists, up to v1.19, and none of the unstable features Fabric
    /// reads (MSC3266's room summary is served at v1.15).
    package static let versions: JSONValue = [
        "versions": [
            "r0.0.1", "r0.1.0", "r0.2.0", "r0.3.0", "r0.4.0", "r0.5.0", "r0.6.0", "r0.6.1", "v1.1", "v1.2", "v1.3", "v1.4", "v1.5",
            "v1.6", "v1.7", "v1.8", "v1.9", "v1.10", "v1.11", "v1.12", "v1.13", "v1.14", "v1.15", "v1.16", "v1.17", "v1.18", "v1.19",
        ],
        "unstable_features": [:],
    ]


    /// The capabilities tuwunel answers: password and profile changes, login tokens, room versions 6 to 12 stable (3 to
    /// 5 unstable) with 12 by default, and its two vendor flags, both off.
    package static let capabilities: JSONValue = [
        "capabilities": [
            "m.change_password": ["enabled": true],
            "m.set_displayname": ["enabled": true],
            "m.set_avatar_url": ["enabled": true],
            "m.3pid_changes": ["enabled": false],
            "m.get_login_token": ["enabled": true],
            "m.profile_fields": ["enabled": true],
            "io.element.msc4452.preview_url": ["enabled": false],
            "org.matrix.msc4267.forget_forced_upon_leave": ["enabled": false],
            "m.room_versions": [
                "default": "12",
                "available": [
                    "3": "unstable", "4": "unstable", "5": "unstable", "6": "stable", "7": "stable", "8": "stable", "9": "stable", "10": "stable",
                    "11": "stable", "12": "stable",
                ],
            ],
        ]
    ]

    /// Row 18's answers for a server the world cannot reach (`example.net`), as tuwunel gives them when its federation
    /// cannot carry a request: installed by the corpus as standing answers and compared with tuwunel's by
    /// `designCorpusScriptsMatchTuwunel`. Resolving one of the server's aliases finds nothing (404 `M_NOT_FOUND`).
    package static let unreachableAlias = ServerResponse.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Room alias not found.")

    /// A join through one of the unreachable server's aliases fails on the server (500 `M_UNKNOWN`).
    package static let unreachableJoin = ServerResponse.matrixError(status: 500, errcode: "M_UNKNOWN", message: "Failed to join the remote room.")

    /// The unreachable server's directory fails to connect (502 `M_CONNECTION_FAILED`).
    package static let unreachableDirectory = ServerResponse.matrixError(
        status: 502, errcode: "M_CONNECTION_FAILED", message: "Failed to reach the remote server's directory.")

    /// The refusal of a join the room's server ACL denies (row 18), a 403 `M_FORBIDDEN` as tuwunel refuses a join it
    /// may not make.
    package static let aclRefusal = ServerResponse.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "This server is banned from the room.")

    /// The media configuration: tuwunel's upload limit, 24 MiB.
    package static let mediaConfig: JSONValue = ["m.upload.size": 25_165_824]

    /// The server-default push rules tuwunel gives a new account (the spec's predefined rules with MSC3930's poll rules
    /// and MSC3664's reply rule), with `{user}` where the rules name the account.
    static let pushRuleTemplate = #"""
        {"global": {
          "override": [
            {"actions": [], "default": true, "enabled": false, "rule_id": ".m.rule.master", "conditions": []},
            {"actions": [], "default": true, "enabled": true, "rule_id": ".m.rule.suppress_notices", "conditions": [{"kind": "event_match", "key": "content.msgtype", "pattern": "m.notice"}]},
            {"actions": ["notify", {"set_tweak": "sound", "value": "default"}], "default": true, "enabled": true, "rule_id": ".m.rule.invite_for_me", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.member"}, {"kind": "event_match", "key": "content.membership", "pattern": "invite"}, {"kind": "event_match", "key": "state_key", "pattern": "{user}"}]},
            {"actions": [], "default": true, "enabled": true, "rule_id": ".m.rule.member_event", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.member"}]},
            {"actions": ["notify", {"set_tweak": "highlight"}, {"set_tweak": "sound", "value": "default"}], "default": true, "enabled": true, "rule_id": ".im.nheko.msc3664.reply", "conditions": [{"kind": "im.nheko.msc3664.related_event_match", "rel_type": "m.in_reply_to", "key": "sender", "pattern": "{user}"}]},
            {"actions": ["notify", {"set_tweak": "sound", "value": "default"}, {"set_tweak": "highlight"}], "default": true, "enabled": true, "rule_id": ".m.rule.is_user_mention", "conditions": [{"kind": "event_property_contains", "key": "content.m\\.mentions.user_ids", "value": "{user}"}]},
            {"actions": ["notify", {"set_tweak": "highlight"}], "default": true, "enabled": true, "rule_id": ".m.rule.is_room_mention", "conditions": [{"kind": "event_property_is", "key": "content.m\\.mentions.room", "value": true}, {"kind": "sender_notification_permission", "key": "room"}]},
            {"actions": ["notify", {"set_tweak": "highlight"}], "default": true, "enabled": true, "rule_id": ".m.rule.tombstone", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.tombstone"}, {"kind": "event_match", "key": "state_key", "pattern": ""}]},
            {"actions": [], "default": true, "enabled": true, "rule_id": ".m.rule.reaction", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.reaction"}]},
            {"actions": [], "default": true, "enabled": true, "rule_id": ".m.rule.room.server_acl", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.server_acl"}, {"kind": "event_match", "key": "state_key", "pattern": ""}]},
            {"actions": [], "default": true, "enabled": true, "rule_id": ".m.rule.suppress_edits", "conditions": [{"kind": "event_property_is", "key": "content.m\\.relates_to.rel_type", "value": "m.replace"}]},
            {"actions": [], "default": true, "enabled": true, "rule_id": ".org.matrix.msc3930.rule.poll_response", "conditions": [{"kind": "event_property_is", "key": "type", "value": "org.matrix.msc3381.poll.response"}]}
          ],
          "underride": [
            {"actions": ["notify", {"set_tweak": "sound", "value": "ring"}], "default": true, "enabled": true, "rule_id": ".m.rule.call", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.call.invite"}]},
            {"actions": ["notify", {"set_tweak": "sound", "value": "default"}], "default": true, "enabled": true, "rule_id": ".m.rule.encrypted_room_one_to_one", "conditions": [{"kind": "room_member_count", "is": "2"}, {"kind": "event_match", "key": "type", "pattern": "m.room.encrypted"}]},
            {"actions": ["notify", {"set_tweak": "sound", "value": "default"}], "default": true, "enabled": true, "rule_id": ".m.rule.room_one_to_one", "conditions": [{"kind": "room_member_count", "is": "2"}, {"kind": "event_match", "key": "type", "pattern": "m.room.message"}]},
            {"actions": ["notify"], "default": true, "enabled": true, "rule_id": ".m.rule.message", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.message"}]},
            {"actions": ["notify"], "default": true, "enabled": true, "rule_id": ".m.rule.encrypted", "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.encrypted"}]},
            {"actions": ["notify", {"set_tweak": "sound", "value": "default"}], "default": true, "enabled": true, "rule_id": ".org.matrix.msc3930.rule.poll_start_one_to_one", "conditions": [{"kind": "room_member_count", "is": "2"}, {"kind": "event_property_is", "key": "type", "value": "org.matrix.msc3381.poll.start"}]},
            {"actions": ["notify"], "default": true, "enabled": true, "rule_id": ".org.matrix.msc3930.rule.poll_start", "conditions": [{"kind": "event_property_is", "key": "type", "value": "org.matrix.msc3381.poll.start"}]},
            {"actions": ["notify", {"set_tweak": "sound", "value": "default"}], "default": true, "enabled": true, "rule_id": ".org.matrix.msc3930.rule.poll_end_one_to_one", "conditions": [{"kind": "room_member_count", "is": "2"}, {"kind": "event_property_is", "key": "type", "value": "org.matrix.msc3381.poll.end"}]},
            {"actions": ["notify"], "default": true, "enabled": true, "rule_id": ".org.matrix.msc3930.rule.poll_end", "conditions": [{"kind": "event_property_is", "key": "type", "value": "org.matrix.msc3381.poll.end"}]}
          ]
        }}
        """#

    /// The server-default push rules of `user`.
    static func pushRules(of user: String) -> JSONValue {
        (try? JSONDocument.parse(Array(pushRuleTemplate.replacing("{user}", with: user).utf8)).root.value()) ?? .null
    }

    /// The routes, in the order the server asks them.
    private func routes() -> [MemoryRoute] {
        let client = "/_matrix/client/"
        return [
            MemoryRoute("design.syncWithoutTimeout", serving: RequestPattern(.get, client + "v3/sync")) { request, _ in
                /* A peer's `/sync` with `timeout=0` that the model has nothing for is answered empty at once, as tuwunel
                   answers it; the worlds park only the long polls that wait (`parkUntilAnswered`), so a peer's look for
                   news never waits for a stimulus that may not come. */
                guard let since = request.queryValue("since"), request.queryValue("timeout") == "0" else {
                    return .pass
                }
                return .answer(LongPolls.empty(since: since))
            },
            MemoryRoute("design.wellKnown", serving: RequestPattern(.get, "/.well-known/matrix/client")) { _, _ in
                .answer(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Not found.")))
            },
            MemoryRoute("design.versions", serving: RequestPattern(.get, client + "versions")) { _, _ in
                .answer(.response(.ok(Self.versions)))
            },
            MemoryRoute("design.authMetadata", serving: RequestPattern(.get, client + "v1/auth_metadata")) { [signIn] _, _ in
                guard let metadata = signIn.authMetadata else {
                    return .answer(.response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "M_UNRECOGNIZED: Not Found")))
                }
                return .answer(.response(.ok(metadata)))
            },
            MemoryRoute("design.loginFlows", serving: RequestPattern(.get, client + "v3/login")) { [signIn] _, _ in
                .answer(.response(.ok(signIn.loginFlows)))
            },
            MemoryRoute("design.oauthRegister", serving: RequestPattern(.post, "/oauth/register")) { [signIn] request, _ in
                .answer(.response(signIn.registerClient(request)))
            },
            MemoryRoute("design.oauthToken", serving: RequestPattern(.post, "/oauth/token")) { [self] request, _ in
                .answer(.response(signIn.token(request) { grant, previous in tokened(grant, previous: previous) }))
            },
            MemoryRoute("design.oauthRevoke", serving: RequestPattern(.post, "/oauth/revoke")) { _, _ in
                .answer(.response(.ok([:])))
            },
            MemoryRoute("design.login", serving: RequestPattern(.post, client + "v3/login")) { [self] request, _ in
                .answer(.response(login(request)))
            },
            MemoryRoute("design.tokenValidity", serving: RequestPattern(.get, client + "v1/register/m.login.registration_token/validity")) { [self] request, _ in
                .answer(.response(.ok(["valid": .bool(request.queryValue("token") == registrationToken)])))
            },
            MemoryRoute("design.usernameAvailable", serving: RequestPattern(.get, client + "v3/register/available")) { [self] request, _ in
                .answer(.response(available(request)))
            },
            MemoryRoute("design.passwordReset", serving: RequestPattern(.post, client + "v3/account/password")) { request, _ in
                guard case .anonymous = request.caller else {
                    return .pass
                }
                return .answer(.response(.matrixError(status: 401, errcode: "M_MISSING_TOKEN", message: "Missing access token.")))
            },
            MemoryRoute("design.capabilities", serving: RequestPattern(.get, client + "v3/capabilities")) { _, _ in
                .answer(.response(.ok(Self.capabilities)))
            },
            MemoryRoute("design.mediaConfig", serving: RequestPattern(.get, client + "v1/media/config")) { _, _ in
                .answer(.response(.ok(Self.mediaConfig)))
            },
            MemoryRoute("design.keyBackup", serving: RequestPattern(.get, client + "v3/room_keys/version")) { _, _ in
                .answer(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "No backup found")))
            },
            MemoryRoute("design.turn", serving: RequestPattern(.get, client + "v3/voip/turnServer")) { _, _ in
                .answer(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Not Found")))
            },
            MemoryRoute("design.filter", serving: RequestPattern(.post, pathPrefix: client + "v3/user/")) { request, _ in
                request.path.hasSuffix("/filter") ? .answer(.response(.ok(["filter_id": "0"]))) : .pass
            },
            MemoryRoute("design.presence", serving: RequestPattern(.put, pathPrefix: client + "v3/presence/")) { _, _ in
                .answer(.response(.ok([:])))
            },
            MemoryRoute("design.presenceRead", serving: RequestPattern(.get, pathPrefix: client + "v3/presence/")) { [self] request, _ in
                let segments = ModelRequest(request)?.segments ?? []
                guard segments.count == 3, segments[2] == "status", let state = presence.withLock({ $0[segments[1]] }) else {
                    return .pass
                }
                return .answer(.response(.ok(["presence": .string(state), "last_active_ago": 60_000])))
            },
            MemoryRoute("design.profile", serving: RequestPattern(.get, pathPrefix: client + "v3/profile/")) { [self] request, _ in
                .answer(.response(profile(request)))
            },
            MemoryRoute("design.directory", serving: RequestPattern(.post, client + "v3/publicRooms")) { [self] request, _ in
                .answer(.response(publicRooms(request)))
            },
            MemoryRoute("design.directoryRead", serving: RequestPattern(.get, client + "v3/publicRooms")) { [self] request, _ in
                .answer(.response(publicRooms(request)))
            },
            MemoryRoute("design.preview", serving: RequestPattern(.get, client + "v1/media/preview_url")) { [self] request, _ in
                .answer(.response(preview(request)))
            },
        ]
    }

    /// The device of `grant` on the model, made with the device ID the OAuth scope named, or re-tokened from `previous`
    /// on a refresh; its token signs the person's requests from now on.
    private func tokened(_ grant: DesignGrant, previous: ModelAccount?) -> ModelAccount? {
        let named = previous ?? ModelAccount(userId: grant.user, deviceId: grant.device, accessToken: AccessToken("design-oauth-unissued"), kind: .full)
        guard let device = try? model.signInAgain(named) else {
            return nil
        }
        signedIn(device)
        return device
    }

    /// Records `device`'s token as its user's and the device as signed in by Fabric, replacing the device's earlier
    /// token (an OAuth refresh).
    private func signedIn(_ device: ModelAccount) {
        tokens.withLock { $0[device.accessToken.revealForAuthorizationHeader()] = device.userId.rawValue }
        loggedIn.withLock { loggedIn in
            var devices = loggedIn[device.userId.rawValue, default: []]
            if let index = devices.firstIndex(where: { $0.deviceId == device.deviceId }) {
                devices[index] = device
            } else {
                devices.append(device)
            }
            loggedIn[device.userId.rawValue] = devices
        }
    }

    /// The answer to a `/login`: with a password, a new device of the person the identifier names, or tuwunel's 403
    /// `M_FORBIDDEN` for an unknown user or a wrong password; with `m.login.token`, a new device of the user single
    /// sign-on issued the token for, or 403 for a token never issued or used already.
    private func login(_ request: ServerRequest) -> ServerResponse {
        let forbidden = ServerResponse.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Wrong username or password.")
        if case .value(let body) = ModelRequest(request)?.json, body["type"]?.string == "m.login.token" {
            guard let token = body["token"]?.string, let user = signIn.redeemLoginToken(token),
                let person = people.withLock({ $0.values.first { $0.account.userId == user } }), let device = try? model.addDevice(for: person.account)
            else {
                return .matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Invalid login token.")
            }
            signedIn(device)
            return Self.loginAnswer(device, serverName: serverName)
        }
        guard case .value(let body) = ModelRequest(request)?.json, let user = Self.user(in: body), let password = body["password"]?.string
        else {
            return .matrixError(status: 400, errcode: "M_BAD_JSON", message: "Missing identifier or password.")
        }
        let localpart = user.hasPrefix("@") ? String(user.dropFirst().prefix { $0 != ":" }) : user
        guard let person = people.withLock({ $0[localpart] }), person.password == password else {
            return forbidden
        }
        let device: ModelAccount
        do throws(ServerModelError) {
            device = try model.addDevice(for: person.account)
        } catch {
            return forbidden
        }
        signedIn(device)
        return Self.loginAnswer(device, serverName: serverName)
    }

    /// A login's answer for `device`.
    private static func loginAnswer(_ device: ModelAccount, serverName: String) -> ServerResponse {
        .ok([
            "user_id": .string(device.userId.rawValue), "access_token": .string(device.accessToken.revealForAuthorizationHeader()),
            "home_server": .string(serverName), "device_id": .string(device.deviceId.rawValue),
        ])
    }

    /// The answer to `GET /register/available`: available for a valid localpart no user holds, else tuwunel's 400
    /// `M_USER_IN_USE` or `M_INVALID_USERNAME`.
    private func available(_ request: ServerRequest) -> ServerResponse {
        guard let name = request.queryValue("username"), !name.isEmpty, let user = try? UserId("@\(name.lowercased()):\(serverName)") else {
            return .matrixError(status: 400, errcode: "M_INVALID_USERNAME", message: "Username is invalid.")
        }
        guard model.devices(of: user).isEmpty else {
            return .matrixError(status: 400, errcode: "M_USER_IN_USE", message: "Desired user ID is already taken.")
        }
        return .ok(["available": true])
    }

    /// The user a login body names: `identifier.user` of an `m.id.user` identifier, or the deprecated top-level `user`.
    private static func user(in body: JSONValue) -> String? {
        body["identifier"]?["user"]?.string ?? body["user"]?.string
    }

    /// The answer to a profile read: the person's display name, photo and shared time zone, or tuwunel's 404 for a user
    /// the server does not hold or a field the person has not set.
    private func profile(_ request: ServerRequest) -> ServerResponse {
        let segments = ModelRequest(request)?.segments ?? []
        let notFound = ServerResponse.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Profile was not found.")
        guard segments.count >= 2, let user = try? UserId(segments[1]), let name = displayName(of: user) else {
            return notFound
        }
        let avatar = avatar(of: user)
        let zone = timeZones.withLock { $0[user.rawValue] }
        switch segments.count {
        case 2:
            var members = [JSONObject.Member(key: JSONKey("displayname"), value: .string(name))]
            if let avatar {
                members.append(JSONObject.Member(key: JSONKey("avatar_url"), value: .string(avatar)))
            }
            if let zone {
                members.append(JSONObject.Member(key: JSONKey("m.tz"), value: .string(zone)))
            }
            return .ok(.object(JSONObject(members: members)))
        case 3 where segments[2] == "displayname":
            return .ok(["displayname": .string(name)])
        case 3 where segments[2] == "avatar_url":
            return avatar.map { .ok(["avatar_url": .string($0)]) } ?? notFound
        default:
            return notFound
        }
    }
}

extension DesignRoutes {
    /// The directory's answer: the listed rooms whose name, topic or alias holds the search term (all of them without
    /// one), in one page, with the estimate tuwunel gives.
    fileprivate func publicRooms(_ request: ServerRequest) -> ServerResponse {
        let parsed = ModelRequest(request)
        let term: String? =
            if case .value(let body) = parsed?.json { body["filter"]?["generic_search_term"]?.string?.lowercased() } else { nil }
        let listed = directory.withLock { $0 }.filter { entry in
            guard let term, !term.isEmpty else {
                return true
            }
            return [entry.name, entry.topic, entry.alias].compactMap(\.self).contains { $0.lowercased().contains(term) }
        }
        return .ok(["chunk": .array(listed.map(\.json)), "total_room_count_estimate": .number(JSONNumber(listed.count))])
    }

    /// The preview's answer: the corpus's OpenGraph answer for the URL, or tuwunel's refusal of a URL it cannot fetch.
    fileprivate func preview(_ request: ServerRequest) -> ServerResponse {
        guard let url = request.queryValue("url"), let answer = previews.withLock({ $0[url] }) else {
            return .matrixError(status: 403, errcode: "M_FORBIDDEN", message: "URL is not allowed to be previewed")
        }
        return .ok(answer)
    }
}

/// A room the corpus lists in a world's directory (`publicRooms`), with the members a directory chunk carries.
package struct DirectoryEntry: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its name.
    package let name: String?
    /// Its topic.
    package let topic: String?
    /// Its canonical alias.
    package let alias: String?
    /// Its joined members.
    package let joinedMembers: Int
    /// Its join rule (`public`, `knock`).
    package let joinRule: String
    /// Whether anyone may read it without joining.
    package let worldReadable: Bool
    /// Whether guests may join.
    package let guestCanJoin: Bool

    /// An entry from its parts.
    package init(
        room: RoomId, name: String?, topic: String?, alias: String?, joinedMembers: Int, joinRule: String, worldReadable: Bool, guestCanJoin: Bool
    ) {
        self.room = room
        self.name = name
        self.topic = topic
        self.alias = alias
        self.joinedMembers = joinedMembers
        self.joinRule = joinRule
        self.worldReadable = worldReadable
        self.guestCanJoin = guestCanJoin
    }

    /// The chunk entry, as the spec's `PublishedRoomsChunk` has it.
    var json: JSONValue {
        var members: [JSONObject.Member] = [
            .init(key: "room_id", value: .string(room.rawValue)), .init(key: "num_joined_members", value: .number(JSONNumber(joinedMembers))),
            .init(key: "world_readable", value: .bool(worldReadable)), .init(key: "guest_can_join", value: .bool(guestCanJoin)),
            .init(key: "join_rule", value: .string(joinRule)),
        ]
        if let name {
            members.append(.init(key: "name", value: .string(name)))
        }
        if let topic {
            members.append(.init(key: "topic", value: .string(topic)))
        }
        if let alias {
            members.append(.init(key: "canonical_alias", value: .string(alias)))
        }
        return .object(JSONObject(members: members))
    }
}

/// A person registered on a design world.
private struct DesignPerson: Sendable {
    /// The first device's account.
    let account: ModelAccount
    /// The password logins check.
    let password: String
    /// The display name profile reads answer.
    let displayName: String
    /// The profile photo's `mxc://` URI, once set.
    let avatar: String?
}

/// The two reads of a login body the scripted `/login` makes.
extension JSONValue {
    /// The member `key` of an object; nil for other values.
    fileprivate subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object[JSONKey(key)]
    }

    /// The string of a string value; nil for other values.
    fileprivate var string: String? {
        guard case .string(let text) = self else {
            return nil
        }
        return text
    }
}
