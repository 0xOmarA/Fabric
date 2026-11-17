internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricNet
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The control lines that act on accounts: sign-in, commands, store probes and notification responses.
extension HostController {
    /// Signs a device in as an account of the root; answers `{"account": key}`. The tokens are the login answer's:
    /// `accessToken`, and when the server issued them `refreshToken`, `expiresInMilliseconds` (`expires_in_ms`) and
    /// `issuedAt` (the answer's `Date` header), which together schedule the proactive refresh at half the lifetime (EI
    /// 1.10); without `issuedAt` the issue instant is unknown and the token is refreshed only at its first rejection.
    /// `sharingPolicy` names the account's sharing policy (EI 1.18): a `SharingPolicy` name, or `default` for an account
    /// that never chose (the spec's default, owner decision 15); without it the account shares with every device of a
    /// user who publishes no cross-signing identity (`crossSignedOrIdentityless`), the choice the system tests' nio peers,
    /// which never cross-sign, need, so a test of the default names `default`.
    func provision(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "homeserver", of: "provision")
        let homeserver: HomeserverURL
        do {
            homeserver = try HomeserverURL(validating: text)
        } catch {
            throw .badRequest("provision has a homeserver that is not a homeserver URL: \(text)")
        }
        let issuedAt: Knowledge<ServerInstant>
        if let date = try arguments.optional(String.self, "issuedAt", of: "provision") {
            guard let instant = HTTPDate.parse(date) else {
                throw .badRequest("provision issuedAt is not an HTTP date: \(date)")
            }
            issuedAt = .known(instant)
        } else {
            issuedAt = .unknown(.notReportedByServer)
        }
        let tokens = IssuedTokens(
            access: AccessToken(try arguments.required(String.self, "accessToken", of: "provision")),
            refresh: RefreshTokenGrant(try arguments.optional(String.self, "refreshToken", of: "provision").map(RefreshToken.init)),
            lifetime: TokenLifetime(milliseconds: try arguments.optional(Int64.self, "expiresInMilliseconds", of: "provision")), issuedAt: issuedAt)
        let policy = try ProvisionedSharingPolicy(member: try arguments.optional(String.self, "sharingPolicy", of: "provision"))
        let request = ProvisionRequest(
            user: try arguments.required(UserId.self, "user", of: "provision"),
            device: try arguments.required(DeviceId.self, "device", of: "provision"), tokens: tokens, homeserver: homeserver, policy: policy)
        let account = try await HostProvisioner(environment: environment).provision(request)
        return ["account": .string(account.rawValue)]
    }

    /// Writes one command to the account's inbox (backbone 4.3: any process submits; the owner imports): `send` (a
    /// text message, `{"room", "body", "transaction", "commandKind"}`, where `commandKind` writes the same payload under
    /// another command kind, such as the one only `--registrations next` knows, BB-A30), `createRoom` (`{"name",
    /// "invite"}`), `membership` (the production `sync.membership` command, `{"room", "action", "user", "via"}`: a join
    /// goes by room ID, as a guest's does), `event` (a `sync.sendRoomEvent` of any kind a composer or room action sends, see
    /// `roomEvent`), `redact` (the production `sync.redact` of an event, `{"room", "event"}`) or `raw` (any kind, for commands this build does not know: `{"kind", "payloadVersion", "room",
    /// "payload"}`). Answers the command's id, the send's transaction ID and where the inbox put it.
    func submit(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "submit")
        let built = try SubmittedCommand(arguments: arguments)
        let receipt = try await submitToInbox(built.command, of: account)
        let placement: JSONValue =
            switch receipt.placement {
            case .appended(let sequence): .string("appended \(sequence)")
            case .alreadyPresent: "alreadyPresent"
            }
        var result = JSONObject(members: [
            JSONObject.Member(key: "command", value: .string(String(describing: receipt.id))), JSONObject.Member(key: "placement", value: placement),
        ])
        if let transaction = built.transaction {
            result["transaction"] = .string(transaction.rawValue)
        }
        return .object(result)
    }

    /// Reads the account's store; answers the probe's JSON (`HostProbes`). `servingPlan` reads the agent host's standing
    /// and needs no account, as `agentRequests`, `agentActivity` and `accessDemand` do; `parkedAgentWork` reads the
    /// account through `ParkedAgentWork`, naming each client and checking its grant through the verified grant set, as
    /// the app's sheets do (agent access 17.3, 4.7).
    func probe(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let probe = try HostProbe(arguments: arguments)
        if case .servingPlan = probe {
            guard let standing else {
                throw .hostFailure("servingPlan reads an agent host's standing")
            }
            return HostProbes.servingPlan(await standing.serving.lastReported)
        }
        if let answer = try await agentAccessProbe(probe) {
            return answer
        }
        let account = try arguments.required(AccountKey.self, "account", of: "probe")
        await ensureSealingKey(of: account)
        guard case .readers(let readers) = await runtime.accounts.readers(for: account) else {
            throw .hostFailure("the account's store cannot be read")
        }
        if case .accessSteps = probe {
            return try await accessSteps(of: account)
        }
        if let answer = try await kindTableProbe(probe, readers: readers) {
            return answer
        }
        if case .parkedAgentWork = probe {
            let grants = try await grantReader()
            let work = ParkedAgentWork(kinds: try accessKinds(), clients: grants, grants: grants)
            do throws(StoreFailure) {
                return HostProbes.parkedAgentWork(try await work.operations(of: account, readers: readers))
            } catch {
                throw .hostFailure("the probe failed: \(error)")
            }
        }
        let own = try await ownDevice(of: account)
        do throws(StoreFailure) {
            return try await readers.read { snapshot throws(StoreFailure) in try HostProbes.answer(probe, own: own, in: snapshot) }.value
        } catch {
            throw .hostFailure("the probe failed: \(error)")
        }
    }

    /// `account`'s device as the registry names it.
    func ownDevice(of account: AccountKey) async throws(ControlFailure) -> OwnDevice {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await environment.registry.account(account)
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        guard case .found(let row) = lookup else {
            throw .hostFailure("the account is not in the registry")
        }
        return OwnDevice(user: row.userId, device: row.deviceId, account: account)
    }

    /// Runs EI's custody check of `account` when this process holds no sealing key for it yet, so a host that owns
    /// nothing (its runtime held, or another process owning) reads and writes the account as the UI role's views do once
    /// a custody check published the key (EI 1.7); the check only reads.
    func ensureSealingKey(of account: AccountKey) async {
        let runtime = environment.runtime
        guard case .unavailable = runtime.custodian.sealingKey(for: account).currentSealingKey() else {
            return
        }
        let custody = StoreCustody(custodian: runtime.custodian, host: runtime.host, bindings: runtime.bindings, root: runtime.paths)
        _ = await custody.check(account, deadline: .background)
    }

    /// A notification response as the platform delivers it, handled by the role's router: `{"identifier", "category",
    /// "action", "text", "activation"}`, where `action` is `defaultClick`, `dismissed`, `reply` (with `text`) or a
    /// registered action's identifier. Answers what the router did.
    func respond(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let delivered = try DeliveredResponseReading.read(arguments)
        let outcome = await surface.respond(delivered)
        return ["outcome": .string(String(describing: outcome))]
    }
}

/// A command built from a `submit` line.
private struct SubmittedCommand {
    /// The command.
    let command: Command
    /// The send's transaction ID, for sends.
    let transaction: TransactionId?

    /// The command of `arguments`.
    init(arguments: JSONView) throws(ControlFailure) {
        if let send = arguments[JSONKey("send")] {
            let room = try send.required(RoomId.self, "room", of: "submit send")
            let body = try send.required(String.self, "body", of: "submit send")
            let transaction: TransactionId
            if let given = try send.optional(String.self, "transaction", of: "submit send") {
                do {
                    transaction = try TransactionId(given)
                } catch {
                    throw .badRequest("submit send has a malformed transaction")
                }
            } else {
                transaction = .generate()
            }
            guard let messageType = try? EventType("m.room.message") else {
                throw .hostFailure("m.room.message is not an event type")
            }
            let payload = SendRoomEventCommand(
                room: room, transaction: transaction, eventType: messageType, content: JSONObject(members: [
                    JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body)),
                ]))
            let typed = try Self.command(payload, lane: payload.queue)
            command = try send.optional(String.self, "commandKind", of: "submit send").map { kind in
                Command(
                    id: typed.id, kind: CommandKindID(kind), payloadVersion: typed.payloadVersion, lane: typed.lane, origin: typed.origin,
                    payload: typed.payload, trace: typed.trace)
            } ?? typed
            self.transaction = transaction
        } else if let create = arguments[JSONKey("createRoom")] {
            let request = CreateRoomRequest(
                name: try create.optional(String.self, "name", of: "submit createRoom"),
                invite: try create.optional([UserId].self, "invite", of: "submit createRoom"))
            command = try Self.command(CreateRoomCommand(request: request), lane: .independent)
            transaction = nil
        } else if let membership = arguments[JSONKey("membership")] {
            let room = try membership.required(RoomId.self, "room", of: "submit membership")
            command = try Self.command(MembershipCommand(room: room, action: try Self.membershipAction(membership)), lane: .serial(.room(room)))
            transaction = nil
        } else if let event = arguments[JSONKey("event")] {
            let payload = try Self.roomEvent(event)
            command = try Self.command(payload, lane: payload.queue)
            transaction = payload.transaction
        } else if let redaction = arguments[JSONKey("redact")] {
            let room = try redaction.required(RoomId.self, "room", of: "submit redact")
            let payload = RedactCommand(
                room: room, target: .event(try redaction.required(EventId.self, "event", of: "submit redact")), reason: .none, transaction: .generate())
            command = try Self.command(payload, lane: .serial(.room(room)))
            transaction = payload.transaction
        } else if let raw = arguments[JSONKey("raw")] {
            command = try Self.raw(raw)
            transaction = nil
        } else {
            throw .badRequest("submit needs send, createRoom, membership, event, redact or raw")
        }
    }

    /// The production `sync.sendRoomEvent` payload of an `event` form, as a composer or a room action builds it:
    /// `{"room", "type", "content", "kind", "target", "thread", "call"}`, where `kind` is `message`, `reaction`, `edit`,
    /// `sticker`, `poll`, `location` or `callSignal`, `target` the event it relates to, `thread` the root of the thread it
    /// is sent into and `call` the call whose signalling lane a call signal takes, as the app's calls send it.
    private static func roomEvent(_ event: JSONView) throws(ControlFailure) -> SendRoomEventCommand {
        let room = try event.required(RoomId.self, "room", of: "submit event")
        let type = try event.required(EventType.self, "type", of: "submit event")
        guard let member = event[JSONKey("content")], case .object(let content)? = try? member.value() else {
            throw .badRequest("submit event needs a content object")
        }
        let kind: OutgoingKind
        switch try event.required(String.self, "kind", of: "submit event") {
        case "message": kind = .message
        case "reaction": kind = .reaction
        case "edit": kind = .edit
        case "sticker": kind = .sticker
        case "poll": kind = .poll
        case "pollResponse": kind = .pollResponse
        case "pollEnd": kind = .pollEnd
        case "location": kind = .location
        case "callSignal": kind = .callSignal
        default: throw .badRequest("submit event has an unknown kind")
        }
        let target = try event.optional(EventId.self, "target", of: "submit event").map(SendTarget.event) ?? .none
        let thread = try event.optional(EventId.self, "thread", of: "submit event").map { SendThread.thread(root: $0) } ?? .main
        // A call signal goes on its call's own lane, as `RoomCallSignals` sends it.
        let lane = try event.optional(CallID.self, "call", of: "submit event").map(SendLane.call) ?? .room
        return SendRoomEventCommand(
            room: room, transaction: .generate(), lane: lane, eventType: type, content: content, kind: kind, target: target, thread: thread)
    }

    /// The action of a `membership` form: `{"action": "join"}` (by room ID, through the servers of `via` when given, as
    /// a link, an alias or a directory entry names them), `leave`, `knock` (no `via`),
    /// `forget`, or `invite`, `kick`, `ban` and `unban` with `user`.
    private static func membershipAction(_ membership: JSONView) throws(ControlFailure) -> MembershipAction {
        let action = try membership.required(String.self, "action", of: "submit membership")
        switch action {
        case "join": return .join(via: try membership.optional([ServerName].self, "via", of: "submit membership") ?? [])
        case "leave": return .leave
        case "invite": return .invite(try membership.required(UserId.self, "user", of: "submit membership"))
        case "kick": return .kick(try membership.required(UserId.self, "user", of: "submit membership"))
        case "ban": return .ban(try membership.required(UserId.self, "user", of: "submit membership"))
        case "unban": return .unban(try membership.required(UserId.self, "user", of: "submit membership"))
        case "knock": return .knock(via: [])
        case "forget": return .forget
        default: throw .badRequest("submit membership has an unknown action \(action)")
        }
    }

    /// A command of a typed payload from the UI.
    private static func command<Payload: CommandPayload>(_ payload: Payload, lane: Lane) throws(ControlFailure) -> Command {
        do {
            return try Command(payload, lane: lane, origin: .ui)
        } catch {
            throw .hostFailure("the payload's version range is empty")
        }
    }

    /// A command of any kind: `{"kind", "payloadVersion", "room", "payload"}`; with `room` it is ordered in that room's
    /// lane, without it it is independent.
    private static func raw(_ raw: JSONView) throws(ControlFailure) -> Command {
        let kind = try raw.required(String.self, "kind", of: "submit raw")
        let number = try raw.required(Int64.self, "payloadVersion", of: "submit raw")
        let version: PayloadVersion
        do {
            version = try PayloadVersion(number)
        } catch {
            throw .badRequest("submit raw has a malformed payloadVersion")
        }
        let lane: Lane = try raw.optional(RoomId.self, "room", of: "submit raw").map { .serial(.room($0)) } ?? .independent
        let payload: JSONValue
        do {
            payload = try raw.member("payload").value()
        } catch {
            throw .badRequest("submit raw needs a payload")
        }
        return Command(id: CommandID.random(), kind: CommandKindID(kind), payloadVersion: version, lane: lane, origin: .ui, payload: payload, trace: TraceID.random())
    }
}

/// Reads a `respond` line into the response the platform would deliver.
private enum DeliveredResponseReading {
    /// The response of `arguments`.
    static func read(_ arguments: JSONView) throws(ControlFailure) -> DeliveredResponse {
        let identifierText = try arguments.required(String.self, "identifier", of: "respond")
        let identifier: NotificationIdentifier
        do {
            identifier = try NotificationIdentifier(identifierText)
        } catch {
            throw .badRequest("respond has a malformed identifier")
        }
        let categoryText = try arguments.required(String.self, "category", of: "respond")
        let category = NotificationCategory(rawValue: categoryText).map(CategoryReading.known) ?? .unknown(categoryText)
        let actionText = try arguments.required(String.self, "action", of: "respond")
        let action: ResponseAction
        switch actionText {
        case "defaultClick": action = .defaultClick
        case "dismissed": action = .dismissed
        case "reply": action = .reply(UserText(try arguments.required(String.self, "text", of: "respond reply")))
        default: action = NotificationAction(rawValue: actionText).map(ResponseAction.action) ?? .unknown(actionText)
        }
        let activation = try arguments.optional(String.self, "activation", of: "respond").map(ActivationText.present) ?? .absent
        return DeliveredResponse(identifier: identifier, category: category, action: action, activation: activation)
    }
}
