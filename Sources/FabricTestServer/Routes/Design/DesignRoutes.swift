internal import FabricAPI
package import FabricCore
package import FabricJSON
internal import Synchronization

/// The routes the design corpus scripts beyond `ServerModel` (DESIGN.md 5.2, W14.17): what a client reads to find and
/// sign in to a server (`.well-known`, which a tenant leaves unconfigured, `/versions`, the login flows, `/login` with a
/// password), the server facts a
/// signed-in client reads in the background (capabilities, the media configuration, filters, push rules, profiles, the
/// key backup's absence, TURN), each answered as tuwunel answers the same request. `designCorpusScriptsMatchTuwunel`
/// (FabricInteropTests) sends each request to a ServerFarm tenant and to these routes and compares the answers' shapes,
/// so a scripted answer that drifts from the server's fails there.
///
/// People sign in with the password the corpus registered them with (`register(_:password:displayName:)`): `/login`
/// adds a device to the model's account, as tuwunel's password login does, and answers its token.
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

    /// The routes for `serverName`, added to `server` before the model's own (so they answer first where both would).
    package init(server: MemoryHomeserver, model: ServerModel, serverName: String) {
        self.serverName = serverName
        self.model = model
        for route in routes() {
            server.addRoute(route)
        }
    }

    /// Registers `localpart` on the model with a first device, signs it in with `password` from now on and shows it as
    /// `displayName`; returns its first device's account, which the person's peer uses.
    package func register(_ localpart: String, password: String, displayName: String) throws(ServerModelError) -> ModelAccount {
        let account = try model.registerUser(localpart)
        people.withLock { $0[localpart] = DesignPerson(account: account, password: password, displayName: displayName) }
        return account
    }

    /// The display name `user` was registered with.
    package func displayName(of user: UserId) -> String? {
        people.withLock { people in people.values.first { $0.account.userId == user }?.displayName }
    }

    /// The `/versions` answer: the spec versions tuwunel lists and no unstable feature the corpus relies on.
    package static let versions: JSONValue = [
        "versions": [
            "r0.0.1", "r0.1.0", "r0.2.0", "r0.3.0", "r0.4.0", "r0.5.0", "r0.6.0", "r0.6.1", "v1.1", "v1.2", "v1.3", "v1.4", "v1.5",
            "v1.6", "v1.7", "v1.8", "v1.9", "v1.10", "v1.11", "v1.12",
        ],
        "unstable_features": [:],
    ]

    /// The login flows: the password and the token a guest upgrade or single sign-on hands back.
    package static let loginFlows: JSONValue = [
        "flows": [["type": "m.login.password"], ["type": "m.login.token", "get_login_token": false]]
    ]

    /// The capabilities: password changes and the room versions tuwunel offers, 10 by default.
    package static let capabilities: JSONValue = [
        "capabilities": [
            "m.change_password": ["enabled": true],
            "m.set_displayname": ["enabled": true],
            "m.set_avatar_url": ["enabled": true],
            "m.3pid_changes": ["enabled": false],
            "m.room_versions": [
                "default": "10",
                "available": [
                    "6": "stable", "7": "stable", "8": "stable", "9": "stable", "10": "stable", "11": "stable",
                ],
            ],
        ]
    ]

    /// The media configuration: the upload limit.
    package static let mediaConfig: JSONValue = ["m.upload.size": 20_971_520]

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
            MemoryRoute("design.authMetadata", serving: RequestPattern(.get, client + "v1/auth_metadata")) { _, _ in
                .answer(.response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "M_UNRECOGNIZED: Not Found")))
            },
            MemoryRoute("design.loginFlows", serving: RequestPattern(.get, client + "v3/login")) { _, _ in
                .answer(.response(.ok(Self.loginFlows)))
            },
            MemoryRoute("design.login", serving: RequestPattern(.post, client + "v3/login")) { [self] request, _ in
                .answer(.response(login(request)))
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
            MemoryRoute("design.pushRules", serving: RequestPattern(.get, pathPrefix: client + "v3/pushrules")) { _, _ in
                .answer(.response(.ok(["global": ["override": [], "content": [], "room": [], "sender": [], "underride": []]])))
            },
            MemoryRoute("design.presence", serving: RequestPattern(.put, pathPrefix: client + "v3/presence/")) { _, _ in
                .answer(.response(.ok([:])))
            },
            MemoryRoute("design.profile", serving: RequestPattern(.get, pathPrefix: client + "v3/profile/")) { [self] request, _ in
                .answer(.response(profile(request)))
            },
        ]
    }

    /// The answer to a password `/login`: a new device of the person the identifier names, or tuwunel's 403
    /// `M_FORBIDDEN` for an unknown user or a wrong password.
    private func login(_ request: ServerRequest) -> ServerResponse {
        let forbidden = ServerResponse.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Wrong username or password.")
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
        return .ok([
            "user_id": .string(device.userId.rawValue), "access_token": .string(device.accessToken.revealForAuthorizationHeader()),
            "home_server": .string(serverName), "device_id": .string(device.deviceId.rawValue),
        ])
    }

    /// The user a login body names: `identifier.user` of an `m.id.user` identifier, or the deprecated top-level `user`.
    private static func user(in body: JSONValue) -> String? {
        body["identifier"]?["user"]?.string ?? body["user"]?.string
    }

    /// The answer to a profile read: the person's display name, or tuwunel's 404 for a user the server does not hold.
    private func profile(_ request: ServerRequest) -> ServerResponse {
        let segments = ModelRequest(request)?.segments ?? []
        guard segments.count >= 2, let user = try? UserId(segments[1]), let name = displayName(of: user) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Profile was not found.")
        }
        switch segments.count {
        case 2: return .ok(["displayname": .string(name)])
        case 3 where segments[2] == "displayname": return .ok(["displayname": .string(name)])
        default: return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Profile was not found.")
        }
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
