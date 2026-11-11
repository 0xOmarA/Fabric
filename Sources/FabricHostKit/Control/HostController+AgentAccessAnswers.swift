internal import FabricAPI
internal import FabricAccount
internal import FabricAgentAccess
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The agent-access control lines of agent access 17.3 that answer what waits for the user, and the lines that change
/// files as another process would (W12.7e's part, CR-W12-109). Each answer goes through the writer its sheet calls (PN
/// 4.4's rule): the Review sheet through `AccessGrantWriter`, the authentication sheet through
/// `account.provideInteractiveAuth` (an account operation) or the identity operations' own writer, the parked-intent
/// sheet through `IntentControl` in the owner's writer, a record sheet's confirming control through its kind's engine
/// command, and account data through the engine's shared-document editor (`sync.editSharedDocument`).
///
/// | Command | Arguments | Effect |
/// |---|---|---|
/// | `reviewAgentClient` | `client` | Review on "New abilities to review": each grant's `consentedClasses` extended to every class its scope admits, re-anchored (4.2 "No silent widening") |
/// | `answerParkedIntent` | `account`, `operation` (hex), `answer` (`retry`, `cancel`) | the parked-intent sheet: the intent reopened or cancelled in the owner's writer (owner) |
/// | `answerUIA` | `account`, `operation` (hex), `password` | the authentication sheet's password stage for the challenge the parked operation waits on |
/// | `answerNeedsUser` | `account`, `operation` (hex), `answer` | the operation's registered `NeedsUserAnswer`, at the intent its destination names (a direct chat's first message parks its own send): a UIA park takes `answer.password`, another park `answer.choice` (`retry`, `cancel`), a `.command` answer submits that kind with `answer.payload` |
/// | `writeAccountData` | `account`, `type`, `room` | `m.recent_emoji` (global) or, with `room`, `m.tag`, through `sync.editSharedDocument` |
/// | `swapStepBodies` | `first`, `second` (step hex) | swaps two `access_step` rows' sealed bodies in `agent.sqlite`, as a file-level change would (AA-S4) |
extension HostController {
    /// Carries out `command` when it is one of these lines; `nil` for any other command.
    func agentAccessAnswerLine(_ command: String, _ arguments: JSONView) async throws(ControlFailure) -> JSONValue? {
        switch command {
        case "reviewAgentClient": return try await reviewAgentClient(arguments)
        case "answerParkedIntent": return try await answerParkedIntent(arguments)
        case "answerUIA": return try await answerUIA(arguments)
        case "answerNeedsUser": return try await answerNeedsUser(arguments)
        case "writeAccountData": return try await writeAccountData(arguments)
        case "swapStepBodies": return try await swapStepBodies(arguments)
        default: return nil
        }
    }

    // MARK: - Review

    /// Review (4.2): every grant of the client keeps its scope and options and consents to every class its scope admits
    /// now, written and re-anchored through `AccessGrantWriter.setGrants`.
    private func reviewAgentClient(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let client = try await clientRecord(named: try arguments.required(String.self, "client", of: "reviewAgentClient"))
        var grants = try await currentGrants(of: client.identity.key)
        guard !grants.isEmpty else {
            throw .hostFailure("reviewAgentClient: the client holds no grant")
        }
        for (account, body) in grants {
            grants[account] = GrantBody(
                scope: body.scope, options: body.options, consentedClasses: body.consentedClasses.union(Self.admitted(by: body.scope)),
                grantedAt: body.grantedAt)
        }
        try await write(grants, of: client, line: "reviewAgentClient")
        return ["client": .string(client.identity.key.hex)]
    }

    // MARK: - Parked work

    /// The parked-intent sheet (4.7): `retry` reopens the operation's intent, `cancel` cancels it, both through
    /// `IntentControl` in one transaction of the owner's writer, as the sheet's controls do.
    private func answerParkedIntent(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "answerParkedIntent")
        let operation = try Self.operation(arguments, of: "answerParkedIntent")
        let choice = try ParkedChoice(try arguments.required(String.self, "answer", of: "answerParkedIntent"), of: "answerParkedIntent")
        return try await answerParked(account: account, operation: operation, choice: choice)
    }

    /// Applies `choice` to `operation`'s parked intent in the owner's writer.
    private func answerParked(account: AccountKey, operation: CommandID, choice: ParkedChoice) async throws(ControlFailure) -> JSONValue {
        let owner = try await owned(account, for: "answerParkedIntent")
        let control = IntentControl(kinds: owner.kinds)
        let id = IntentID(operation)
        let outcome: String
        do throws(StoreFailure) {
            outcome = try await owner.writer.write(.commandImport(TraceID.random()), context: commitContext) { txn throws(StoreFailure) -> String in
                switch choice {
                case .retry: String(describing: try control.reopen(id, in: &txn))
                case .cancel: String(describing: try control.cancel(id, in: &txn))
                }
            }.value
        } catch {
            throw .hostFailure("answerParkedIntent could not write the answer: \(error)")
        }
        return ["outcome": .string(outcome)]
    }

    /// The authentication sheet's password stage (4.7, EI 1.9): the challenge the operation's intent waits on, answered
    /// through `account.provideInteractiveAuth` for an account operation or the identity operations' writer.
    private func answerUIA(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "answerUIA")
        let operation = try Self.operation(arguments, of: "answerUIA")
        let password = Passphrase(try arguments.required(String.self, "password", of: "answerUIA"))
        return try await answerUIA(account: account, operation: operation, password: password)
    }

    /// Answers the challenge `operation`'s intent waits on with `password`: an account operation's through
    /// `account.provideInteractiveAuth`, an identity operation's through the `identity` line's own answer
    /// (`IdentityRun.answer`).
    private func answerUIA(account: AccountKey, operation: CommandID, password: Passphrase) async throws(ControlFailure) -> JSONValue {
        let device = try await identityDevice(of: account)
        let id = IntentID(operation)
        switch try await waitingChallenge(of: id, on: account) {
        case .accountOperation(let kind, let challenge):
            let attempt = InteractiveAuthAttempt(
                auth: UIAAuthData(session: challenge.session, stage: .password(identifier: .user(device.user.rawValue), password: password)),
                completedBefore: challenge.completed)
            let command: Command
            do {
                command = try Command(InteractiveAuthCommand(intent: id, operation: kind, reply: .submit(attempt)), lane: .independent, origin: .ui)
            } catch {
                throw .hostFailure("the authentication reply could not be built: \(error)")
            }
            _ = try await submitToInbox(command, of: account)
            return ["answered": "accountOperation"]
        case .identityOperation(let challenge):
            let run = IdentityRun(
                owner: try await owned(account, for: "answerUIA"), device: device, context: commitContext,
                clock: OpenedClock.continuous(of: environment.time.source))
            try await run.answer(challenge, of: id, with: password)
            return ["answered": "identityOperation"]
        }
    }

    /// `answerNeedsUser` (4.7): the operation's registered answer, read from its status with the server's kinds.
    private func answerNeedsUser(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "answerNeedsUser")
        let operation = try Self.operation(arguments, of: "answerNeedsUser")
        guard let answer = arguments[JSONKey("answer")], !answer.isNull else {
            throw .badRequest("answerNeedsUser needs answer")
        }
        let kinds: RegisteredKinds
        if let composed = serving.kinds {
            kinds = composed
        } else {
            kinds = try hostKinds()
        }
        let source = ProcessOperationsSource(access: access, kinds: kinds, relays: AccountChangeRelays())
        let lookup: OperationLookupResult
        do {
            lookup = try await source.operations(for: account).operation(operation)
        } catch {
            throw .hostFailure("answerNeedsUser could not read the operation: \(error)")
        }
        guard case .found(let record) = lookup, case .needsUser(let reason) = record.status else {
            throw .hostFailure("answerNeedsUser: the operation does not wait for the user")
        }
        let parked: CommandID =
            switch reason.destination {
            case .parkedIntent(let command): command
            case .record: operation
            }
        switch reason.answer {
        case .parkSheet(.interactiveAuthRequired):
            let password = Passphrase(try answer.required(String.self, "password", of: "answerNeedsUser"))
            return try await answerUIA(account: account, operation: parked, password: password)
        case .parkSheet:
            let choice = try ParkedChoice(try answer.required(String.self, "choice", of: "answerNeedsUser"), of: "answerNeedsUser")
            return try await answerParked(account: account, operation: parked, choice: choice)
        case .command(let kind):
            guard let payload = answer[JSONKey("payload")], !payload.isNull else {
                throw .badRequest("answerNeedsUser needs answer.payload for a command answer")
            }
            let version: PayloadVersion
            let value: JSONValue
            do {
                version = try PayloadVersion(1)
                value = try payload.value()
            } catch {
                throw .badRequest("answerNeedsUser has a malformed payload: \(error)")
            }
            let command = Command(id: CommandID.random(), kind: kind, payloadVersion: version, lane: .independent, origin: .ui, payload: value, trace: TraceID.random())
            _ = try await submitToInbox(command, of: account)
            return ["command": .string(HexText.text(of: command.id.bytes)), "kind": .string(kind.rawValue)]
        }
    }

    // MARK: - Files changed as another process would

    /// Account data through the engine's shared-document editor (`sync.editSharedDocument`, DC 13): global
    /// `m.recent_emoji` (one more use of 👍) or, with `room`, `m.tag` (the tag `u.fabric.host`).
    private func writeAccountData(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "writeAccountData")
        let type = try arguments.required(String.self, "type", of: "writeAccountData")
        let room = try arguments.optional(RoomId.self, "room", of: "writeAccountData")
        let edit: JSONValue
        switch (type, room) {
        case ("m.recent_emoji", nil): edit = ["recentEmoji", ["used", "👍"]]
        case ("m.tag", .some(let room)): edit = ["roomTags", .string(room.rawValue), ["add", "u.fabric.host", .null]]
        default: throw .badRequest("writeAccountData writes m.recent_emoji, or m.tag with a room")
        }
        let command: Command
        do {
            let document = try JSONDocument.parse(edit.encoded())
            command = try Command(EditSharedDocumentCommand(try KeyedDocumentEdit(json: document.root)), lane: .independent, origin: .ui)
        } catch {
            throw .hostFailure("the account-data edit could not be built: \(error)")
        }
        _ = try await submitToInbox(command, of: account)
        return ["command": .string(HexText.text(of: command.id.bytes))]
    }

    /// Swaps the sealed bodies of two `access_step` rows in `agent.sqlite`, keeping everything else of each row, as a
    /// change to the file by another process would (AA-S4): each body then fails its row's associated data.
    private func swapStepBodies(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let first = try Self.step(arguments, "first")
        let second = try Self.step(arguments, "second")
        let swapped: Bool
        do throws(StoreFailure) {
            swapped = try await environment.agentStore.swapAccessStepBodies(first, second)
        } catch {
            throw .hostFailure("the step rows could not be written: \(error)")
        }
        guard swapped else {
            throw .hostFailure("swapStepBodies: both steps need a row")
        }
        return [:]
    }

    // MARK: - Reads

    /// The challenge `id` waits on, by the operation's kind.
    private func waitingChallenge(of id: IntentID, on account: AccountKey) async throws(ControlFailure) -> WaitingChallenge {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .hostFailure("the account's store cannot be read")
        }
        let found: WaitingChallenge?
        do throws(StoreFailure) {
            found = try await readers.read { snapshot throws(StoreFailure) -> WaitingChallenge? in
                guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                    return nil
                }
                if header.kind == IdentityOperationsKind.id {
                    guard case .found(let payload) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: snapshot),
                        let challenge = payload.pendingChallenge
                    else {
                        return nil
                    }
                    return .identityOperation(challenge)
                }
                for operation in AccountManagement.interactiveOperations where operation.kindID == header.kind {
                    return try Self.accountChallenge(operation, of: id, in: snapshot).map { .accountOperation(header.kind, $0) }
                }
                return nil
            }.value
        } catch {
            throw .hostFailure("the operation could not be read: \(error)")
        }
        guard let found else {
            throw .hostFailure("the operation waits on no authentication")
        }
        return found
    }

    /// The challenge an account operation of `Operation`'s kind waits on.
    private static func accountChallenge<Operation: AccountOperation>(
        _ operation: Operation.Type, of id: IntentID, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> UIAChallenge? {
        guard case .found(let payload) = try IntentRecords.payload(of: id, as: AccountOperationKind<Operation>.self, in: snapshot),
            case .awaitingUser(let challenge) = payload.authentication
        else {
            return nil
        }
        return challenge
    }

    /// The host's command kinds (production's, and the fixtures' under `--registrations fixtures`), for a host whose
    /// server is not composed.
    private func hostKinds() throws(ControlFailure) -> RegisteredKinds {
        do {
            return try environment.options.registrations.accessKindTable()
        } catch {
            throw .hostFailure("the agent-access kinds could not be registered: \(error)")
        }
    }

    /// The `operation` argument: a command's 16 bytes in hex.
    private static func operation(_ arguments: JSONView, of command: String) throws(ControlFailure) -> CommandID {
        let text = try arguments.required(String.self, "operation", of: command)
        guard let bytes = GrantHex.bytes(of: text), let id = try? CommandID(bytes: bytes) else {
            throw .badRequest("\(command) operation is 16 bytes of hex")
        }
        return id
    }

    /// A step argument: 16 bytes of hex.
    private static func step(_ arguments: JSONView, _ key: String) throws(ControlFailure) -> StepID {
        let text = try arguments.required(String.self, JSONKey(key), of: "swapStepBodies")
        guard let bytes = GrantHex.bytes(of: text), let step = try? StepID(bytes: bytes) else {
            throw .badRequest("swapStepBodies \(key) is 16 bytes of hex")
        }
        return step
    }
}

/// The parked-intent sheet's two controls.
private enum ParkedChoice {
    /// Retry: the intent is reopened.
    case retry
    /// Cancel: the intent is cancelled.
    case cancel

    /// The choice `text` names, or a bad request of `command`.
    init(_ text: String, of command: String) throws(ControlFailure) {
        switch text {
        case "retry": self = .retry
        case "cancel": self = .cancel
        default: throw .badRequest("\(command) answer is retry or cancel")
        }
    }
}

/// The challenge a parked operation waits on, by who answers it.
private enum WaitingChallenge: Sendable {
    /// An account operation of this intent kind: `account.provideInteractiveAuth` answers it.
    case accountOperation(IntentKindID, UIAChallenge)
    /// An identity operation: its own writer answers it.
    case identityOperation(UIAChallenge)
}
