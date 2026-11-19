internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import Foundation

/// The window lines (ES 1.4.7, 1.8.1, 1.8.2, 1.8.11; PLAN W12.4): the reads and actions the window's panes run, each
/// through the production component the pane uses, so a system test can perform every action an account is offered
/// behind the proxy's rules in either role. The window's own wiring of these components is FabricAppRole's and is
/// checked by its composition tests; what these lines show is what the components send and what they get back.
///
/// | Command | Arguments | Effect |
/// |---|---|---|
/// | `preview` | `account`, `room` | the preview pane's summary and, for a world-readable room, peek through `DirectoryReaderPreviews` over the account's `DirectoryReader`: `{"room", "worldReadable", "content", "events"}` |
/// | `directory` | `account` | File › Join Room's listing (no search terms, the user's homeserver): `{"rooms": [{"room", "guestsCanJoin"}]}` |
/// | `resolveAlias` | `account`, `alias` | a room link's alias resolution (`GET /directory/room/{alias}`): `{"room", "servers"}` |
/// | `profile` | `account`, `user` | a profile card's lookup through `ServerPeopleDirectory`: `{"lookup", "displayName"}` |
/// | `searchMessages` | `account`, `text` | the search pane's first page over the account's local index: `{"events": [...]}` |
/// | `jump` | `account`, `room`, `event` | a permalink's focus (DC 7.5) through the lease's `PaginationController` (owner): `{"result"}` |
/// | `joinSuccessor` | `account`, `room`, `successor`, `tombstoneSender` | "Join the new room": `SuccessorJoinCommands`' join and migration in the inbox |
/// | `exportKeys`, `importKeys` | `account`, `file`, `passphrase` | the security pane's Export Keys and Import Keys through the lease (owner, app) |
///
/// ```
/// {"cmd": "preview", "args": {"account": "…", "room": "!r:server"}}
/// {"cmd": "exportKeys", "args": {"account": "…", "file": "/…/keys.txt", "passphrase": "…"}}
/// ```
extension HostController {
    /// What the preview pane shows of `room`: its source's summary (`DirectoryReaderPreviews`, the one `RoomPreviewModel`
    /// reads, which builds the summary from the room's state when a guest's token-less summary read is refused) and,
    /// for a world-readable room, its peek, asked in the model's order.
    func preview(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "preview")
        let room = try arguments.required(RoomId.self, "room", of: "preview")
        let source = DirectoryReaderPreviews(reader: DirectoryReader(device: try await ownDevice(of: account), sender: environment.runtime.network.sender))
        let summary: RoomPreviewSummary
        do throws(NetworkFailure) {
            summary = try await source.summary(of: .room(room), via: [])
        } catch {
            throw .hostFailure("the preview's summary failed: \(error)")
        }
        var answer = JSONObject(members: [
            JSONObject.Member(key: "room", value: .string(summary.id.rawValue)), JSONObject.Member(key: "worldReadable", value: .bool(summary.worldReadable)),
        ])
        guard summary.worldReadable else {
            answer["content"] = "notPeekable"
            answer["events"] = .array([])
            return .object(answer)
        }
        do throws(NetworkFailure) {
            let peek = try await source.peek(summary.id)
            answer["content"] = "peeked"
            answer["events"] = .array(peek.events.map { $0.jsonValue() })
        } catch {
            answer["content"] = .string("peekFailed \(error)")
            answer["events"] = .array([])
        }
        return .object(answer)
    }

    /// The first page of the user's homeserver's public directory, listed without search terms as a guest's Join Room
    /// lists it (ES 1.4.7).
    func directory(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "directory")
        let reader = DirectoryReader(device: try await ownDevice(of: account), sender: environment.runtime.network.sender)
        do throws(NetworkFailure) {
            let page = try await reader.publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 50, since: nil))
            let rooms: [JSONValue] = page.rooms.map { room in ["room": .string(room.id.rawValue), "guestsCanJoin": .bool(room.guestsCanJoin)] }
            return ["rooms": .array(rooms)]
        } catch {
            throw .hostFailure("the directory could not be listed: \(error)")
        }
    }

    /// The room `alias` names, as a room link's resolution asks the server before anything opens (ES 1.8.2).
    func resolveAlias(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "resolveAlias")
        let alias = try arguments.required(RoomAlias.self, "alias", of: "resolveAlias")
        let reader = DirectoryReader(device: try await ownDevice(of: account), sender: environment.runtime.network.sender)
        do throws(NetworkFailure) {
            let resolved = try await reader.resolve(alias)
            return ["room": .string(resolved.room.rawValue), "servers": .array(resolved.servers.map { .string($0.rawValue) })]
        } catch {
            throw .hostFailure("the alias could not be resolved: \(error)")
        }
    }

    /// The profile a profile card shows for `user`, through the account's `ServerPeopleDirectory` (the one
    /// `AccountSearches` builds for the window).
    func profile(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "profile")
        let user = try arguments.required(UserId.self, "user", of: "profile")
        let own = try await ownDevice(of: account)
        let lookup = await ServerPeopleDirectory(account: account, user: own.user, sender: environment.runtime.network.sender).profile(of: user)
        switch lookup {
        case .found(let name):
            return ["lookup": "found", "displayName": name.map { .string($0.revealForDisplay()) } ?? .null]
        case .notFound: return ["lookup": "notFound"]
        case .failed(let failure): return ["lookup": .string("failed \(failure)")]
        case .cancelled: return ["lookup": "cancelled"]
        }
    }

    /// The first page of the search pane's message search for `text` over the whole account, through the account's
    /// message search from the process's engines (`RuntimeEnvironment.search`) with the damage sink the window uses.
    func searchMessages(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "searchMessages")
        let text = try arguments.required(String.self, "text", of: "searchMessages")
        await ensureSealingKey(of: account)
        guard case .readers(let readers) = await runtime.accounts.readers(for: account) else {
            throw .hostFailure("the account's store cannot be read")
        }
        let own = try await ownDevice(of: account)
        let search = environment.runtime.search.account(
            AccountSearchParts(
                account: account, user: own.user, readers: readers, damage: AccountSearchDamage(account: account, coordinator: runtime.coordinator),
                searchFile: { [coordinator = runtime.coordinator] in await coordinator.runtime(of: account)?.searchFile }))
        let outcome: SearchOutcome
        do throws(SearchFailure) {
            outcome = try await search.view().firstPage(SearchQuery(text: UserText(text), scope: .account, sequence: 1))
        } catch {
            throw .hostFailure("the search failed: \(error)")
        }
        switch outcome {
        case .page(let page): return ["events": .array(page.hits.map { .string($0.event.rawValue) })]
        case .superseded: throw .hostFailure("the line's one query was superseded")
        }
    }

    /// A permalink to `event` in `room` opened: the lease's `PaginationController` focuses on it (DC 7.5), serving a
    /// placed event from the store and fetching the context of any other. Answers the focus result's case.
    func jump(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "jump")
        let room = try arguments.required(RoomId.self, "room", of: "jump")
        let event = try arguments.required(EventId.self, "event", of: "jump")
        let owner = try await owned(account, for: "jump")
        let sender = environment.runtime.network.sender
        let time = environment.time.source
        guard case .current(let controller) = owner.leaseScoped(PaginationController.self, build: { owner.paginationController(sender: sender, time: time) })
        else {
            throw .hostFailure("jump needs this host to own the account")
        }
        switch await controller.paginate(.focus(room, event)) {
        case .focused(.placed): return ["result": "placed"]
        case .focused(let other): return ["result": .string("\(other)")]
        case .paged, .nothingToFill, .unavailable, .failing, .storeFailed, .threadFailing, .threadNotStarted, .focusedDate:
            throw .hostFailure("a focus demand answered as a gap demand")
        }
    }

    /// "Join the new room" on a tombstoned room (DC 9.8): the two commands of `SuccessorJoinCommands`, the join on the
    /// successor's lane and the settings' migration, written to the inbox as the banner writes them.
    func joinSuccessor(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "joinSuccessor")
        let room = try arguments.required(RoomId.self, "room", of: "joinSuccessor")
        let successor = try arguments.required(RoomId.self, "successor", of: "joinSuccessor")
        let sender = try arguments.required(UserId.self, "tombstoneSender", of: "joinSuccessor")
        let commands = SuccessorJoinCommands(predecessor: room, successor: successor, tombstoneSender: sender)
        let join: Command
        let migration: Command
        do {
            join = try Command(commands.join, lane: .serial(.room(successor)), origin: .ui)
            migration = try Command(commands.migration, lane: .independent, origin: .ui)
        } catch {
            throw .hostFailure("a successor command's version range is empty")
        }
        let joined = try await submitToInbox(join, of: account)
        let migrated = try await submitToInbox(migration, of: account)
        return ["join": .string(String(describing: joined.id)), "migration": .string(String(describing: migrated.id))]
    }

    /// The security pane's Export Keys (EI 1.31) into `file` under `passphrase`, answered once the export ended.
    func exportKeys(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let transfer = try await KeyFileLine(arguments, of: "exportKeys", in: self)
        let ticket = transfer.owner.exportKeys(KeyExportRequest(destination: transfer.file, passphrase: transfer.passphrase))
        switch await Self.outcome(of: ticket, in: transfer.owner.keyExports) {
        case .some(.exported(let sessions, let skipped)): return ["sessions": .number(JSONNumber(sessions)), "skipped": .number(JSONNumber(skipped))]
        case .some(.failed(let failure)): throw .hostFailure("the export failed: \(failure)")
        case .none: throw .hostFailure("the export's lease ended first")
        }
    }

    /// The security pane's Import Keys (EI 1.31) from `file` under `passphrase`, answered once the import ended.
    func importKeys(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let transfer = try await KeyFileLine(arguments, of: "importKeys", in: self)
        let ticket = transfer.owner.importKeys(KeyImportRequest(source: transfer.file, passphrase: transfer.passphrase))
        switch await Self.outcome(of: ticket, in: transfer.owner.keyImports) {
        case .some(.imported(let counts)):
            let refused = counts.refused
            return [
                "imported": .number(JSONNumber(counts.imported)), "held": .number(JSONNumber(counts.held)),
                "already_here": .number(JSONNumber(counts.alreadyHere)), "refused": .number(JSONNumber(refused.total)),
                "unreadable": .number(JSONNumber(refused.unreadable)), "unsupported_algorithm": .number(JSONNumber(refused.unsupportedAlgorithm)),
                "invalid_signing_key": .number(JSONNumber(refused.invalidSigningKey)), "no_signing_key": .number(JSONNumber(refused.noSigningKey)),
                "contradicting": .number(JSONNumber(refused.contradicting)),
            ]
        case .some(.failed(let failure, _)): throw .hostFailure("the import failed: \(failure)")
        case .none: throw .hostFailure("the import's lease ended first")
        }
    }

    /// The outcome of `ticket` in `transfers` once it finished, as the security pane waits for it; `nil` when the
    /// lease's queue ended first. A completion announced before the wait began is in the stream's buffer.
    private static func outcome<Request: Sendable, Outcome: Sendable>(
        of ticket: KeyTransferTicket, in transfers: KeyTransfers<Request, Outcome>
    ) async -> Outcome? {
        if case .finished(let outcome) = transfers.status(of: ticket) {
            return outcome
        }
        for await completion in transfers.completions where completion.ticket == ticket {
            return completion.outcome
        }
        if case .finished(let outcome) = transfers.status(of: ticket) {
            return outcome
        }
        return nil
    }
}

/// The arguments of a key file line, with the owner that runs it: only the app drains the key file jobs (`appOnly`).
private struct KeyFileLine {
    /// The account's owner in this host.
    let owner: AccountRuntime
    /// The file.
    let file: URL
    /// The passphrase.
    let passphrase: Passphrase

    /// The parts of `arguments` for `command`, run by `controller`'s owner of the account.
    init(_ arguments: JSONView, of command: String, in controller: HostController) async throws(ControlFailure) {
        guard case .app = controller.environment.options.role else {
            throw .hostFailure("only the app runs \(command)")
        }
        let account = try arguments.required(AccountKey.self, "account", of: command)
        file = URL(fileURLWithPath: try arguments.required(String.self, "file", of: command))
        passphrase = Passphrase(try arguments.required(String.self, "passphrase", of: command))
        owner = try await controller.owned(account, for: command)
    }
}
