import FabricAPI
package import FabricCore
package import FabricJSON
internal import Synchronization

/// The stateful routes of a `MemoryHomeserver`: a homeserver's accounts, rooms, sends, to-device messages, keys and
/// account data, so a test runs a client or an `InProcessPeer` against server behaviour instead of scripting it answer
/// by answer (docs/TESTING.md 2, "Servers"; ES 1.13). Every rule it models is checked once against tuwunel by
/// FakeServerModelInteropTests, in plain HTTP, and follows tuwunel where tuwunel and the spec differ.
///
/// The model adds its routes to the server when it is made. They answer on arrival, inside the server's critical
/// section, so a client's request and everything it causes are one step: a send that concerns a device whose `/sync`
/// is parked answers that `/sync` at once (see `SyncRoute.swift` for what a `/sync` holds). A request the model does
/// not serve (an endpoint it has no route for, an initial `/sync` of a caller it does not know, a `since` it did not
/// issue) is passed on to the server's own rules and the test's scripts; scripts queued or standing for a request are
/// asked before any route.
///
/// Callers are known by their bearer token (FabricNet over `MemoryTransport`, an `InProcessPeer`) or, for components
/// that take a `RequestSender`, by the account key `bind(_:to:)` ties to an account. Accounts come from the routes
/// (`POST /register`) or from `registerUser`/`registerGuest`/`addDevice`, which a test calls to set up the world before
/// the client starts.
///
/// ```swift
/// let server = MemoryHomeserver(time: time)
/// let model = ServerModel(server: server)
/// let alice = try model.registerUser("alice")
/// let peer = try InProcessPeer(connection: server, account: alice)
/// ```
package final class ServerModel: Sendable {
    /// The server whose routes these are.
    package let server: MemoryHomeserver
    /// The model's state; taken inside the server's critical section by the routes, never the other way round. The
    /// routes hold the store and not the model, so the server and the model never hold each other.
    private let state: ModelStore

    /// A model of a server called `serverName` whose registration-token stage takes `registrationToken`, added to
    /// `server` as routes; every `/sync` gives at most the last `timelineLimit` events of a room.
    package convenience init(
        server: MemoryHomeserver, serverName: String = "example.org",
        registrationToken: String = "model-registration-token", guests: GuestRegistration = .allowed,
        timelineLimit: Int = 10
    ) {
        self.init(
            server: server,
            state: ModelState(
                serverName: serverName, registrationToken: registrationToken, guestRegistration: guests,
                timelineLimit: max(timelineLimit, 1)))
    }

    /// A model holding `state`, added to `server` as routes.
    private init(server: MemoryHomeserver, state: ModelState) {
        self.server = server
        self.state = ModelStore(state)
        for route in Self.routes(self.state) {
            server.addRoute(route)
        }
    }

    // MARK: Forks

    /// A model holding a copy of this one's world as it stands now, added to `server` as routes: a suite builds one
    /// world per test process and each test forks it (DESIGN.md 5.2, `DesignCorpusTemplate`), instead of registering and
    /// seeding again. The copy is the whole model state: the users and their devices with their tokens (revoked ones
    /// stay revoked), device keys, one-time and fallback keys and to-device queues; the cross-signing keys and device-list
    /// changes; the rooms with every event (redactions applied) and the stream position, so a `since` the parent issued
    /// reads the fork's stream from there; sent transactions, account data (tags included), receipts and typing; the
    /// `RequestSender` bindings and open user-interactive sessions; and the rules (server name, registration token, guest
    /// registration and gate, guest upgrade emulation, timeline limit, held syncs). Identifiers continue from the
    /// parent's counters, so a fork and its parent mint the same next IDs, each in its own world. Every value is copied,
    /// so nothing written to one ever shows in the other. Not copied: an upgrade answer held back, which answers a request
    /// the parent's server holds, and the guest gate's refusal count (`guestRequestsRefused`), which starts at 0.
    ///
    /// `server` is usually the parent server's fork (`MemoryHomeserver.fork(time:)`), whose scripts and rules it copied;
    /// the fork's routes are added after the ones `server` already has.
    package func fork(onto server: MemoryHomeserver) -> ServerModel {
        let copy = state.withLock { state -> ModelState in
            var copy = state
            copy.forkReset()
            return copy
        }
        return ServerModel(server: server, state: copy)
    }

    // MARK: Accounts

    /// Registers the full user `@localpart:<server>` with a first device, as an operator would.
    package func registerUser(_ localpart: String) throws(ServerModelError) -> ModelAccount {
        try makeAccount { state throws(ModelRefusal) in try state.register(localpart: localpart, kind: .full, deviceId: nil) }
    }

    /// Registers a guest with a first device.
    package func registerGuest() throws(ServerModelError) -> ModelAccount {
        try makeAccount { state throws(ModelRefusal) in
            let localpart = state.newGuestLocalpart()
            return try state.register(localpart: localpart, kind: .guest, deviceId: nil)
        }
    }

    /// A new device of `account`'s user with a token of its own: a password login.
    package func addDevice(for account: ModelAccount) throws(ServerModelError) -> ModelAccount {
        try makeAccount { state throws(ModelRefusal) in
            state.addDevice(user: account.userId.rawValue, deviceId: nil)
        }
    }

    /// A password login of `account`'s user on the same device (the login's `device_id`): the device keeps its keys and
    /// gets a new token, and its old token is revoked, as a server answers a re-login of a device it lists. A test scripts
    /// the `/login` answer with the result, since the model serves no `/login`.
    package func signInAgain(_ account: ModelAccount) throws(ServerModelError) -> ModelAccount {
        try makeAccount { state throws(ModelRefusal) in
            state.addDevice(user: account.userId.rawValue, deviceId: account.deviceId.rawValue)
        }
    }

    /// The devices the server lists for `user` (`GET /devices`), in creation order, each with whether it uploaded device
    /// keys: a new device an interrupted upgrade created stays listed without keys (EI 1.36).
    package func devices(of user: UserId) -> [ModelDevice] {
        state.withLock { state in
            state.listedDevices(of: user.rawValue).compactMap { record in
                (try? DeviceId(record.device)).map { ModelDevice(id: $0, hasKeys: record.deviceKeys != nil) }
            }
        }
    }

    /// Deletes `devices` of `user` as a server's `POST /delete_devices` does once its authentication passed: they leave
    /// `GET /devices` and their tokens are refused.
    package func deleteDevices(_ devices: [DeviceId], of user: UserId) {
        state.withLock { state in
            for device in devices {
                state.deleteDevice(DeviceRef(user: user.rawValue, device: device.rawValue))
            }
        }
    }

    /// Makes the `RequestSender` caller `key` act as `account`'s device.
    package func bind(_ key: AccountKey, to account: ModelAccount) {
        state.withLock {
            $0.bindings[key] = DeviceRef(user: account.userId.rawValue, device: account.deviceId.rawValue)
        }
    }

    /// The account of the live device `account` names, with its current token and kind (an upgrade changes both).
    package func current(_ account: ModelAccount) -> ModelAccount? {
        state.withLock {
            $0.account(DeviceRef(user: account.userId.rawValue, device: account.deviceId.rawValue))
        }
    }

    // MARK: Guests

    /// Sets what guests may call: every operation (tuwunel), or only the spec's list (`GuestGate.strict`), refusing
    /// the rest with 403 `M_GUEST_ACCESS_FORBIDDEN`.
    package func setGuestGate(_ gate: GuestGate) {
        state.withLock { $0.guestGate = gate }
    }

    /// Sets how a guest upgrade is answered.
    package func setGuestUpgrade(_ upgrade: GuestUpgrade) {
        state.withLock { $0.upgrade = upgrade }
    }

    /// Delivers the upgrade answer `OldGuestToken.revokedBeforeAnswer` or `.keptAnswerHeld` held back; `false` when none
    /// is held or its request is no longer parked.
    @discardableResult
    package func releaseHeldUpgrade() -> Bool {
        var released = false
        server.update { context in
            guard let held = state.withLock({ state -> HeldAnswer? in
                defer { state.heldUpgrade = nil }
                return state.heldUpgrade
            }),
                let parked = context.parked.first(where: { $0.request == held.request })
            else {
                return
            }
            context.answer(parked.exchange, with: .response(held.response))
            released = true
        }
        return released
    }

    /// Guest requests the strict gate refused.
    package var guestRequestsRefused: Int {
        state.withLock { $0.guestForbidden }
    }

    // MARK: Test faults

    /// Holds back every `/sync` of `account`'s device from now on, as a server whose answers are delayed would: the
    /// parked one stays parked whatever the routes write, and later ones park on arrival, while the device's other
    /// requests are answered as before. A fault the test injects, not a rule of tuwunel's, so no interop check
    /// covers it; `releaseSyncs(of:)` ends it.
    package func holdSyncs(of account: ModelAccount) {
        _ = state.withLock { $0.heldSyncs.insert(DeviceRef(user: account.userId.rawValue, device: account.deviceId.rawValue)) }
    }

    /// Ends `holdSyncs(of:)` for `account`'s device and answers its parked `/sync` at once when the stream has something
    /// for it since that request's `since`, as any arrival would.
    package func releaseSyncs(of account: ModelAccount) {
        server.update { context in
            state.withLock { state in
                _ = state.heldSyncs.remove(DeviceRef(user: account.userId.rawValue, device: account.deviceId.rawValue))
                state.wake(&context)
            }
        }
    }

    // MARK: Stimuli

    /// Queues a to-device event of `type` with `content` from `sender` for `recipient`'s device, as if `sender` had
    /// sent it now, and answers the recipient's parked `/sync`: a message that arrives late, or one the test writes.
    package func deliverToDevice(type: String, content: JSONValue, from sender: UserId, to recipient: ModelAccount) {
        let device = DeviceRef(user: recipient.userId.rawValue, device: recipient.deviceId.rawValue)
        server.update { context in
            state.withLock { state in
                guard let index = state.deviceIndex(device) else {
                    return
                }
                let message = QueuedToDevice(
                    position: state.nextPosition(), sender: sender.rawValue, type: type, content: content)
                state.devices[index].toDevice.append(message)
                state.wake(&context)
            }
        }
    }

    /// Stores an event of `type` from `sender` in `room` with `content` as given, whatever its shape (a string where an
    /// object belongs, as a hostile server or a buggy client's event reaches every member), and answers the parked
    /// `/sync`s it concerns, as a send would; returns its ID. A room the model does not hold stores nothing. The send
    /// route refuses such content, so a test that needs a malformed event writes it here.
    @discardableResult
    package func appendEvent(type: String, content: JSONValue, from sender: UserId, in room: RoomId) -> EventId? {
        var appended: String?
        server.update { context in
            state.withLock { state in
                guard state.rooms[room.rawValue] != nil else {
                    return
                }
                appended = state.append(
                    to: room.rawValue, sender: sender.rawValue, type: type, stateKey: nil, content: content, now: context.now)
                state.wake(&context)
            }
        }
        return appended.flatMap { try? EventId($0) }
    }

    /// Stores a state event of `type` and `stateKey` from `sender` in `room` with `content`, as the room's current state
    /// of that key, and answers the parked `/sync`s it concerns, as a send of it would; returns its ID. A room the model
    /// does not hold stores nothing. A test writes a display name or a room name with it, which the peers have no step for.
    @discardableResult
    package func appendState(type: String, stateKey: String, content: JSONValue, from sender: UserId, in room: RoomId) -> EventId? {
        var appended: String?
        server.update { context in
            state.withLock { state in
                guard state.rooms[room.rawValue] != nil else {
                    return
                }
                appended = state.append(
                    to: room.rawValue, sender: sender.rawValue, type: type, stateKey: stateKey, content: content, now: context.now)
                state.wake(&context)
            }
        }
        return appended.flatMap { try? EventId($0) }
    }

    /// Publishes the cross-signing keys of `upload` (a `POST /keys/device_signing/upload` body: a new `master_key` and the
    /// self-signing and user-signing keys it signs) as `user`'s, replacing any published ones, as another client's
    /// identity reset does once it answered the password stage the route asks for there (tuwunel's rule,
    /// `FakeServerModelInteropTests`), which the model never completes: a device-list change of `user` that answers
    /// the parked `/sync` of every device it concerns. A stimulus the test writes, as `deliverToDevice` is.
    package func resetIdentity(of user: UserId, publishing upload: JSONValue) {
        server.update { context in
            state.withLock { state in
                state.crossSigning[user.rawValue] = CrossSigningRecord(
                    master: upload.field("master_key"), selfSigning: upload.field("self_signing_key"), userSigning: upload.field("user_signing_key"))
                state.deviceListChanges.append(DeviceListChange(user: user.rawValue, position: state.nextPosition()))
                state.wake(&context)
            }
        }
    }

    // MARK: Inspection

    /// The one-time keys `account`'s device has left.
    package func oneTimeKeyCount(of account: ModelAccount) -> Int {
        state.withLock { state in
            state.deviceIndex(DeviceRef(user: account.userId.rawValue, device: account.deviceId.rawValue))
                .map { state.devices[$0].oneTimeKeys.count } ?? 0
        }
    }

    /// The to-device messages queued for `account`'s device and not yet acknowledged.
    package func queuedToDevice(for account: ModelAccount) -> Int {
        state.withLock { state in
            state.deviceIndex(DeviceRef(user: account.userId.rawValue, device: account.deviceId.rawValue))
                .map { state.devices[$0].toDevice.count } ?? 0
        }
    }

    /// The events of `room` in order, as a member sees them.
    package func timeline(of room: RoomId) -> [ModelEvent] {
        state.withLock { state in
            state.rooms[room.rawValue]?.events.map {
                ModelEvent(
                    eventId: $0.eventId, sender: $0.sender, type: $0.type, stateKey: $0.stateKey, content: $0.content)
            } ?? []
        }
    }

    /// The current membership of `user` in `room`.
    package func membership(of user: UserId, in room: RoomId) -> String? {
        state.withLock { $0.rooms[room.rawValue]?.membership(of: user.rawValue) }
    }

    // MARK: Routes

    /// Runs `make` on the state and returns the account of the device it made.
    private func makeAccount(_ make: (inout ModelState) throws(ModelRefusal) -> DeviceRef) throws(ServerModelError)
        -> ModelAccount
    {
        let made = state.withLock { state -> Result<ModelAccount, ServerModelError> in
            do throws(ModelRefusal) {
                let device = try make(&state)
                guard let account = state.account(device) else {
                    return .failure(.inconsistent)
                }
                return .success(account)
            } catch {
                return .failure(.refused(error.response.status))
            }
        }
        return try made.get()
    }

    /// The routes the model adds, in the order the server asks them: the guest gate first, then one per endpoint.
    private static func routes(_ state: ModelStore) -> [MemoryRoute] {
        let client = "/_matrix/client/v3/"
        let route = RouteMaker(state: state)
        return HTTPMethod.allCases.map { method in
            MemoryRoute("model.guestGate", serving: RequestPattern(method, pathPrefix: "/_matrix/client/")) { request, _ in
                state.withLock { $0.gate(request) }
            }
        } + [
            route("model.register", .post, exact: client + "register") { state, request, _, _ throws(ModelRefusal) in
                switch try state.register(request) {
                case .answer(let response): .answer(.response(response))
                case .hold: .park
                }
            },
            route("model.whoami", .get, exact: client + "account/whoami") { state, _, device, _ throws(ModelRefusal) in
                .answer(.response(state.whoami(try device())))
            },
            route("model.createRoom", .post, exact: client + "createRoom") { state, request, device, now throws(ModelRefusal) in
                .answer(.response(try state.createRoom(request, by: try device(), now: now)))
            },
            route("model.join", .post, prefix: client + "join/") { state, request, device, now throws(ModelRefusal) in
                guard request.matches(["join", nil]) else {
                    return .pass
                }
                return .answer(.response(try state.join(request.segments[1], by: try device(), now: now)))
            },
            route("model.knock", .post, prefix: client + "knock/") { state, request, device, now throws(ModelRefusal) in
                guard request.matches(["knock", nil]) else {
                    return .pass
                }
                return .answer(.response(try state.knock(request.segments[1], request, by: try device(), now: now)))
            },
            route("model.rooms", .post, prefix: client + "rooms/") { state, request, device, now throws(ModelRefusal) in
                switch (request.segments.count, request.segments.last) {
                case (3, "join"): .answer(.response(try state.join(request.segments[1], by: try device(), now: now)))
                case (3, "leave"): .answer(.response(state.leave(request.segments[1], by: try device(), now: now)))
                case (3, "invite"):
                    .answer(.response(try state.invite(request.segments[1], request, by: try device(), now: now)))
                case (3, "kick"):
                    .answer(.response(try state.kick(request.segments[1], request, by: try device(), now: now)))
                case (3, "ban"):
                    .answer(.response(try state.ban(request.segments[1], request, by: try device(), now: now)))
                case (3, "unban"):
                    .answer(.response(try state.unban(request.segments[1], request, by: try device(), now: now)))
                case (3, "upgrade"):
                    .answer(.response(try state.upgrade(request.segments[1], request, by: try device(), now: now)))
                case (5, _) where request.matches(["rooms", nil, "receipt", nil, nil]):
                    .answer(
                        .response(
                            state.receipt(
                                request.segments[1], type: request.segments[3], eventId: request.segments[4],
                                thread: (try? request.requireJSON())?.field("thread_id")?.textValue, by: try device(), now: now)))
                default: .pass
                }
            },
            route("model.rooms", .put, prefix: client + "rooms/") { state, request, device, now throws(ModelRefusal) in
                let segments = request.segments
                if request.matches(["rooms", nil, "send", nil, nil]) {
                    return .answer(
                        .response(
                            try state.send(
                                segments[1], type: segments[3], transactionId: segments[4], request, by: try device(),
                                now: now)))
                }
                if request.matches(["rooms", nil, "state", nil]) || request.matches(["rooms", nil, "state", nil, nil]) {
                    return .answer(
                        .response(
                            try state.putState(
                                segments[1], type: segments[3], stateKey: segments.count == 5 ? segments[4] : "", request,
                                by: try device(), now: now)))
                }
                if request.matches(["rooms", nil, "typing", nil]) {
                    return .answer(
                        .response(try state.setTyping(segments[1], user: segments[3], request, by: try device(), now: now)))
                }
                if request.matches(["rooms", nil, "redact", nil, nil]) {
                    return .answer(.response(try state.redact(segments[1], eventId: segments[3], request, by: try device(), now: now)))
                }
                return .pass
            },
            route("model.rooms", .get, prefix: client + "rooms/") { state, request, device, _ throws(ModelRefusal) in
                let segments = request.segments
                if request.matches(["rooms", nil, "state"]) {
                    return .answer(.response(try state.getState(segments[1], type: nil, stateKey: "", by: try device())))
                }
                if request.matches(["rooms", nil, "members"]) {
                    return .answer(.response(try state.members(segments[1], by: try device())))
                }
                if request.matches(["rooms", nil, "messages"]) {
                    return .answer(.response(try state.messages(segments[1], request, by: try device())))
                }
                if request.matches(["rooms", nil, "context", nil]) {
                    return .answer(.response(try state.context(segments[1], eventId: segments[3], request, by: try device())))
                }
                if request.matches(["rooms", nil, "state", nil]) || request.matches(["rooms", nil, "state", nil, nil]) {
                    return .answer(
                        .response(
                            try state.getState(
                                segments[1], type: segments[3], stateKey: segments.count == 5 ? segments[4] : "",
                                format: request.query("format"), by: try device())))
                }
                return .pass
            },
            route("model.joinedRooms", .get, exact: client + "joined_rooms") { state, _, device, _ throws(ModelRefusal) in
                .answer(.response(state.joinedRooms(of: try device())))
            },
            route("model.sync", .get, exact: client + "sync") { state, request, device, now throws(ModelRefusal) in
                let since = request.query("since")
                let position = since.flatMap(ModelState.position(of:))
                if since != nil, position == nil {
                    return .pass
                }
                guard let caller = try? device() else {
                    return state.presentsRevokedToken(device.caller) ? .answer(.response(ModelRefusal.unknownToken.response)) : .pass
                }
                guard !state.heldSyncs.contains(caller) else {
                    return .park
                }
                guard let answer = state.sync(for: caller, since: position, rooms: ModelState.roomFilter(of: request.request), now: now) else {
                    return .pass
                }
                return .answer(.response(answer))
            },
            route("model.sendToDevice", .put, prefix: client + "sendToDevice/") { state, request, device, _ throws(ModelRefusal) in
                guard request.matches(["sendToDevice", nil, nil]) else {
                    return .pass
                }
                return .answer(
                    .response(
                        try state.sendToDevice(
                            request, type: request.segments[1], transactionId: request.segments[2], by: try device())))
            },
            route("model.keys", .post, exact: client + "keys/upload") { state, request, device, _ throws(ModelRefusal) in
                .answer(.response(try state.uploadKeys(request, by: try device())))
            },
            route("model.keys", .post, exact: client + "keys/query") { state, request, device, _ throws(ModelRefusal) in
                .answer(.response(try state.queryKeys(request, by: try device())))
            },
            route("model.keys", .post, exact: client + "keys/device_signing/upload") { state, request, device, _ throws(ModelRefusal) in
                .answer(.response(try state.uploadSigningKeys(request, by: try device())))
            },
            route("model.keys", .post, exact: client + "keys/signatures/upload") { state, request, device, _ throws(ModelRefusal) in
                .answer(.response(try state.uploadSignatures(request, by: try device())))
            },
            route("model.devices", .get, exact: client + "devices") { state, _, device, _ throws(ModelRefusal) in
                let user = try device().user
                let listed = state.listedDevices(of: user).map { JSONValue.object(["device_id": .string($0.device)]) }
                return .answer(.response(.ok(["devices": .array(listed)])))
            },
            route("model.keys", .post, exact: client + "keys/claim") { state, request, device, _ throws(ModelRefusal) in
                _ = try device()
                return .answer(.response(try state.claimKeys(request)))
            },
            route("model.accountData", .put, prefix: client + "user/") { state, request, device, _ throws(ModelRefusal) in
                let segments = request.segments
                if request.matches(["user", nil, "account_data", nil]) {
                    return .answer(
                        .response(
                            try state.putAccountData(
                                request, user: segments[1], room: nil, type: segments[3], by: try device())))
                }
                if request.matches(["user", nil, "rooms", nil, "account_data", nil]) {
                    return .answer(
                        .response(
                            try state.putAccountData(
                                request, user: segments[1], room: segments[3], type: segments[5], by: try device())))
                }
                if request.matches(["user", nil, "rooms", nil, "tags", nil]) {
                    return .answer(.response(try state.putTag(segments[5], room: segments[3], request, by: try device())))
                }
                return .pass
            },
            route("model.tags", .delete, prefix: client + "user/") { state, request, device, _ throws(ModelRefusal) in
                guard request.matches(["user", nil, "rooms", nil, "tags", nil]) else {
                    return .pass
                }
                return .answer(.response(state.deleteTag(request.segments[5], room: request.segments[3], by: try device())))
            },
            route("model.accountData", .get, prefix: client + "user/") { state, request, device, _ throws(ModelRefusal) in
                let segments = request.segments
                if request.matches(["user", nil, "account_data", nil]) {
                    return .answer(
                        .response(try state.getAccountData(user: segments[1], room: nil, type: segments[3], by: try device())))
                }
                if request.matches(["user", nil, "rooms", nil, "account_data", nil]) {
                    return .answer(
                        .response(
                            try state.getAccountData(
                                user: segments[1], room: segments[3], type: segments[5], by: try device())))
                }
                if request.matches(["user", nil, "rooms", nil, "tags"]) {
                    return .answer(.response(state.getTags(room: segments[3], by: try device())))
                }
                return .pass
            },
        ]
    }
}

/// The model's state behind its lock: a class of its own, so the routes the server keeps hold it and not the model.
final class ModelStore: Sendable {
    /// The state.
    private let mutex: Mutex<ModelState>

    /// A store of `state`.
    init(_ state: ModelState) {
        mutex = Mutex(state)
    }

    /// Runs `body` on the state under the lock.
    func withLock<Result>(_ body: (inout ModelState) -> Result) -> Result {
        mutex.withLock { body(&$0) }
    }
}

/// Makes the model's routes over one store.
private struct RouteMaker {
    /// The store the routes act on.
    let state: ModelStore

    /// What a route does with a parsed request: its reply, or the refusal answered as a Matrix error.
    typealias Handler = @Sendable (inout ModelState, ModelRequest, DeviceLookup, ServerInstant) throws(ModelRefusal)
        -> RouteReply

    /// A route named `name` for `method` on exactly `path`.
    func callAsFunction(_ name: String, _ method: HTTPMethod, exact path: String, _ handle: @escaping Handler)
        -> MemoryRoute
    {
        route(name, RequestPattern(method, path), handle)
    }

    /// A route named `name` for `method` on paths starting with `prefix`.
    func callAsFunction(_ name: String, _ method: HTTPMethod, prefix: String, _ handle: @escaping Handler)
        -> MemoryRoute
    {
        route(name, RequestPattern(method, pathPrefix: prefix), handle)
    }

    /// The route: parses the request, runs `handle` on the state with a lookup of the caller's device, answers a
    /// refusal with its Matrix error, then answers every parked `/sync` the change concerns.
    private func route(_ name: String, _ match: RequestPattern, _ handle: @escaping Handler) -> MemoryRoute {
        let state = state
        return MemoryRoute(name, serving: match) { request, context in
            guard let parsed = ModelRequest(request) else {
                return .pass
            }
            let now = context.now
            return state.withLock { state -> RouteReply in
                let lookup = DeviceLookup(caller: request.caller, state: state)
                let reply: RouteReply
                do throws(ModelRefusal) {
                    reply = try handle(&state, parsed, lookup, now)
                } catch {
                    reply = .answer(.response(error.response))
                }
                state.wake(&context)
                return reply
            }
        }
    }
}

/// The caller's device, looked up when a handler needs it, so an endpoint that answers without a credential (or
/// passes) never refuses an anonymous caller.
struct DeviceLookup {
    /// The caller.
    let caller: ServerCaller
    /// The device, or the refusal of the caller.
    private let resolved: Result<DeviceRef, ModelRefusal>

    /// The lookup of `caller` in `state`.
    init(caller: ServerCaller, state: ModelState) {
        self.caller = caller
        do throws(ModelRefusal) {
            resolved = .success(try state.device(of: caller))
        } catch {
            resolved = .failure(error)
        }
    }

    /// The device, or the 401 a server answers.
    func callAsFunction() throws(ModelRefusal) -> DeviceRef {
        try resolved.get()
    }
}

/// An event of a room as `ServerModel.timeline(of:)` shows it.
package struct ModelEvent: Sendable, Equatable {
    /// The event ID.
    package let eventId: String
    /// The sender's user ID.
    package let sender: String
    /// The type.
    package let type: String
    /// The state key of a state event.
    package let stateKey: String?
    /// The content.
    package let content: JSONValue
}

/// What guests may call.
package enum GuestGate: Sendable, Equatable {
    /// Every operation, as tuwunel allows.
    case open
    /// Only the operations of `oracle`'s list for a server advertising `advertising`; any other is refused with 403
    /// `M_GUEST_ACCESS_FORBIDDEN` and counted.
    case strict(GuestAccessOracle, advertising: SpecVersion)
}

/// Why the model refused a setup call of the test.
package enum ServerModelError: Error, Sendable, Equatable {
    /// The model answered with this status: the user exists, guests are disabled.
    case refused(Int)
    /// The device the model made has no account: a model defect.
    case inconsistent
}

extension ModelState {
    /// The guest gate's decision for an arriving request: a guest token's call outside the strict list is answered 403
    /// `M_GUEST_ACCESS_FORBIDDEN`; everything else passes to the next route.
    mutating func gate(_ request: ServerRequest) -> RouteReply {
        guard case .strict(let oracle, let advertising) = guestGate,
            let device = try? device(of: request.caller), users[device.user]?.kind == .guest,
            !oracle.allows(request.method, request.path, query: request.query, advertising: advertising)
        else {
            return .pass
        }
        guestForbidden &+= 1
        return .answer(.response(ModelRefusal.guestAccessForbidden.response))
    }

    /// Answers every parked `/sync` of the model's callers that now has something: its delta, or 401 for a token the
    /// model revoked meanwhile. A device whose syncs the test holds (`heldSyncs`) is left parked.
    mutating func wake(_ context: inout RouteContext) {
        for parked in context.parked(matching: .sync) {
            guard let since = parked.request.queryValue("since").flatMap(ModelState.position(of:)) else {
                continue
            }
            if presentsRevokedToken(parked.request.caller) {
                context.answer(parked.exchange, with: .response(ModelRefusal.unknownToken.response))
                continue
            }
            guard let device = try? device(of: parked.request.caller), !heldSyncs.contains(device),
                let answer = sync(for: device, since: since, rooms: ModelState.roomFilter(of: parked.request), now: context.now)
            else {
                continue
            }
            context.answer(parked.exchange, with: .response(answer))
        }
    }
}

/// One device the model lists for a user.
package struct ModelDevice: Sendable, Equatable {
    /// Its ID.
    package let id: DeviceId
    /// Whether it uploaded device keys.
    package let hasKeys: Bool
}
