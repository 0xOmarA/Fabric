package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricPresentation
internal import FabricProtocol
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The headless backends of Room Settings' Permissions, General (addresses, directory listing) and Moderation (server
/// ACL, policy server) sections (W12.2, W14.10; R053, R041, R056, R059, owner decision 2): each reads the store, decides
/// in FabricSync whether the change is allowed, and records it as commands of the account on their lanes, so a change
/// made offline is sent later (DC 12.1, 13). Nothing here waits for the server; `follow(_:)` answers once the server
/// took or refused what was queued, a refusal keeping its code (`M_BAD_ALIAS` reads as `.connection(.refused(.badAlias))`).
/// A shared-document edit and a `sync.setState` write delete their succeeded rows, so each is followed by what its
/// settlement leaves (`StateDocumentEditLanded`, `StateWriteLanded`), never by the row alone, which would read a success
/// as a withdrawal.
///
/// ```swift
/// if case .queued(let change) = await admin.roomSettings.setLevel(.user(bob), to: try PowerLevel(50), in: room) {
///     let end = await admin.roomSettings.follow(change)
/// }
/// ```
nonisolated package struct RoomSettingsAdmin: Sendable {
    /// The account's user.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool.
    let readers: ReaderPool
    /// Follows queued commands.
    let follower: IntentFollower
    /// The directory reader of the account's device: local aliases, directory visibility, alias resolution.
    let directory: DirectoryReader
    /// The request coordinator, which asks a policy server's well-known.
    let sender: any RequestSender

    /// How the change queued as `change` ended: accepted once the server took every one of its commands, otherwise the
    /// end of the first, in the order they were recorded, that did not end accepted. The command recorded last is
    /// followed first; once it ended it was imported, so every command recorded before it was too (the owner imports in
    /// recording order), and an earlier command already gone from the store is read by what its settlement left even if
    /// no read ever found it.
    package func follow(_ change: QueuedAdminChange) async -> CommandEnd {
        let last = await end(of: change.last, imports: .read)
        var ends: [CommandEnd] = []
        for command in change.earlier {
            ends.append(await end(of: command, imports: .known))
        }
        return (ends + [last]).first { $0 != .accepted } ?? .accepted
    }

    /// How `command` ended, read as its landing says.
    private func end(of command: QueuedAdminCommand, imports: ImportKnowledge) async -> CommandEnd {
        switch command.landing {
        case .intentState:
            await follower.end(of: command.intent, shownBy: IntentStateOnly(), imports: imports)
        case .stateDocument(let edit, let bound):
            await follower.end(
                of: command.intent, shownBy: StateDocumentEditLanded(edit: edit, intent: command.intent, syncedAfter: bound), imports: imports)
        case .stateWrite(let write, let bound):
            await follower.end(of: command.intent, shownBy: StateWriteLanded(write: write, syncedAfter: bound), imports: imports)
        }
    }

    // MARK: Permissions

    /// The room's permissions as the account reads them (`RoomPermissions`); unavailable when the store cannot be read.
    package func permissions(of room: RoomId) async -> AdminStoreReading<RoomPermissions> {
        let user = user
        return await read { snapshot throws(StoreFailure) in try RoomPermissions.read(of: room, for: user, in: snapshot) }
    }

    /// Sets the level of `target` to `level`, refused before queueing when the room's rules or the account's own power
    /// forbid it (`RoomPermissions.setting(_:to:)`).
    package func setLevel(_ target: PermissionTarget, to level: PowerLevel, in room: RoomId) async -> AdminEditOutcome {
        switch await permissions(of: room) {
        case .read(.known(let permissions)):
            switch permissions.setting(target, to: level) {
            case .edit(let edit): return await submit(edit)
            case .refused(let refusal): return .refused(.permissions(refusal))
            }
        case .read(.confirmedAbsent): return .refused(.noPowerLevels)
        case .read(.unknown), .read(.unavailable), .storeUnreadable: return .failed(.storage)
        }
    }

    // MARK: Addresses

    /// The room's main and alternative addresses from its state.
    package func addresses(of room: RoomId) async -> AdminStoreReading<RoomAddresses> {
        let user = user
        return await read { snapshot throws(StoreFailure) in try RoomAddresses.read(of: room, for: user, in: snapshot) }
    }

    /// The aliases the user's homeserver holds for the room (`GET /rooms/{roomId}/aliases`).
    package func localAliases(of room: RoomId) async -> Result<[RoomAlias], NetworkFailure> {
        do {
            return .success(try await directory.localAliases(of: room))
        } catch {
            return .failure(error)
        }
    }

    /// Publishes `alias` for the room in the server's directory (`PUT /directory/room/{roomAlias}`, `sync.roomAdmin`).
    package func publish(_ alias: RoomAlias, in room: RoomId) async -> AdminEditOutcome {
        await submit(RoomAdminCommand(.publishAlias(alias, room: room)), lane: .independent, landing: .intentState)
    }

    /// Removes `alias` from the directory. When it is the room's main address, the main address's clearing (an edit of
    /// `m.room.canonical_alias`) is recorded first and the removal only once the clearing is: a clearing refused before
    /// queueing, or one the store cannot take, records nothing. While the room's addresses cannot be read (the store
    /// cannot be read, or the room's state does not show `m.room.canonical_alias` yet), whether the alias is the main
    /// address is not known, so nothing is recorded either and the answer is `.failed(.storage)`. The two run on their
    /// own lanes (the document's and `independent`), so the server may take either first, and nothing holds the removal
    /// back when the clearing fails later (a power change while offline): `follow(_:)` then reports the clearing's
    /// failure, and on a server that does not drop a deleted alias from `m.room.canonical_alias` itself, the room still
    /// names it.
    package func removeAlias(_ alias: RoomAlias, from room: RoomId) async -> AdminEditOutcome {
        var clearing: QueuedAdminChange?
        switch await addresses(of: room) {
        case .read(.known(let addresses)) where addresses.main == alias:
            switch await editAddresses(.clearMain, in: room) {
            case .queued(let change): clearing = change
            case .refused(let refusal): return .refused(refusal)
            case .failed(let failure): return .failed(failure)
            }
        case .read(.known), .read(.confirmedAbsent): break
        case .read(.unknown), .read(.unavailable), .storeUnreadable: return .failed(.storage)
        }
        let removal = await submit(RoomAdminCommand(.removeAlias(alias, room: room)), lane: .independent, landing: .intentState)
        guard case .queued(let removed) = removal, let clearing else {
            return removal
        }
        return .queued(clearing.then(removed))
    }

    /// Edits the room's `m.room.canonical_alias` with `patch` (a shared-document edit). An alias the patch newly names is
    /// resolved first and refused when it does not point at this room (`GET /directory/room/{roomAlias}`), and the edit
    /// is refused when the account may not send the event.
    package func editAddresses(_ patch: CanonicalAliasPatch, in room: RoomId) async -> AdminEditOutcome {
        let user = user
        let verdict = await read { snapshot throws(StoreFailure) -> Knowledge<CapabilityVerdict> in
            guard let type = try? EventType("m.room.canonical_alias") else {
                return .unknown(.partialData)
            }
            return .known(try RoomFacts(account: user).capabilities(of: room, in: snapshot).sendState(type, stateKey: ""))
        }
        if case .read(.known(.denied(let denial))) = verdict {
            return .refused(.addresses(.denied(denial)))
        }
        if let alias = patch.named {
            do {
                guard try await directory.resolve(alias).room == room else {
                    return .refused(.addresses(.notThisRoom(alias)))
                }
            } catch {
                guard case .rejected(_, status: 404) = error else {
                    return .failed(.connection(ConnectionNotice(error)))
                }
                return .refused(.addresses(.notThisRoom(alias)))
            }
        }
        return await submit(.canonicalAlias(room, patch))
    }

    /// Whether the user's homeserver lists the room in its public directory.
    package func directoryVisibility(of room: RoomId) async -> Result<DirectoryVisibility, NetworkFailure> {
        do {
            return .success(try await directory.visibility(of: room))
        } catch {
            return .failure(error)
        }
    }

    /// Lists the room in the directory or takes it out (`PUT /directory/list/room/{roomId}`, `sync.roomAdmin`).
    package func setDirectoryVisibility(_ visibility: DirectoryVisibility, of room: RoomId) async -> AdminEditOutcome {
        await submit(RoomAdminCommand(.setDirectoryVisibility(room, visibility)), lane: .independent, landing: .intentState)
    }

    // MARK: Server ACL

    /// The room's server ACL as Moderation shows it to everyone (read-only for an account that may not change it).
    package func serverACL(of room: RoomId) async -> AdminStoreReading<ServerACLDisplay> {
        await read { snapshot throws(StoreFailure) in try ServerACLDisplay.read(of: room, in: snapshot) }
    }

    /// Applies `patch` to the room's server ACL, refused before queueing below the `m.room.server_acl` level or when the
    /// result would shut out the account's own server (`ServerACLEditing`).
    package func editServerACL(_ patch: ServerACLPatch, in room: RoomId) async -> AdminEditOutcome {
        let user = user
        let decision = await read { snapshot throws(StoreFailure) -> Knowledge<ServerACLDecision> in
            .known(try ServerACLEditing.edit(patch, in: room, by: user, in: snapshot))
        }
        switch decision {
        case .read(.known(.edit(let edit))): return await submit(edit)
        case .read(.known(.refused(let refusal))): return .refused(.serverACL(refusal))
        case .read(.confirmedAbsent), .read(.unknown), .read(.unavailable), .storeUnreadable: return .failed(.storage)
        }
    }

    // MARK: Policy server

    /// The room's policy server setting for an account of `capabilities` (owner decision 2): offered only on a server that
    /// advertises v1.18 (`policy_servers.md`), changeable only with the power to send `m.room.policy`, read-only otherwise.
    /// On an older server a policy server the room already names is still a fact of the room, shown read-only with the
    /// note that this server does not check with it (`notCheckedByServer`); without one there is nothing to show.
    package func policyServer(of room: RoomId, capabilities: AccountCapabilities) async -> PolicyServerSetting {
        let user = user
        guard case .known(let versions) = capabilities.versions, versions.advertises(atLeast: MatrixVersion(major: 1, minor: 18)) else {
            let named = await read { snapshot throws(StoreFailure) in try RoomPolicyServer.read(of: room, for: user, in: snapshot) }
            guard case .read(.known(.named(let naming))) = named else {
                return .notSupported
            }
            return .notCheckedByServer(naming)
        }
        let reading = await read { snapshot throws(StoreFailure) -> Knowledge<PolicyServerState> in
            let current = try RoomPolicyServer.read(of: room, for: user, in: snapshot)
            guard case .known(let server) = current, let type = try? EventType("m.room.policy") else {
                return current.map { PolicyServerState(current: $0, change: .readOnly) }
            }
            let verdict = try RoomFacts(account: user).capabilities(of: room, in: snapshot).sendState(type, stateKey: "")
            let change: PolicyServerChange =
                switch verdict {
                case .allowed, .unknown: .changeable
                case .denied: .readOnly
                }
            return .known(PolicyServerState(current: server, change: change))
        }
        switch reading {
        case .read(.known(let state)): return .supported(state)
        case .read(.confirmedAbsent), .read(.unknown), .read(.unavailable), .storeUnreadable: return .notRead
        }
    }

    /// Looks up the key `server` publishes for being a policy server, to show it before anything is saved.
    package func lookUpPolicyServer(_ server: ServerName) async -> Result<PolicyServerOffer, NetworkFailure> {
        do {
            return .success(try await PolicyServerDiscovery.lookup(server, sender: sender))
        } catch {
            return .failure(error)
        }
    }

    /// Names `offer`'s server as the room's policy server, refused before queueing while no user of that server has
    /// joined the room (`m.room.policy.yaml`: `via` "MUST have a joined user in the room").
    package func setPolicyServer(_ offer: PolicyServerOffer, in room: RoomId) async -> AdminEditOutcome {
        let user = user
        let present = await read { snapshot throws(StoreFailure) -> Knowledge<Bool> in
            .known(try RoomPolicyServer.hasJoinedMember(on: offer.server, in: room, facts: RoomFacts(account: user), in: snapshot))
        }
        guard case .read(.known(true)) = present else {
            return .refused(.policyServerHasNoMember(offer.server))
        }
        do {
            let designation = try PolicyServerDiscovery.designation(of: offer, in: room)
            let bound = try await echoBound()
            return await submit(designation, lane: .serial(.room(room)), landing: .stateWrite(designation, syncedAfter: bound))
        } catch {
            Log.ui.error("a policy server could not be named: \(cases: error)")
            return .failed(.storage)
        }
    }

    /// Removes the room's policy server at once: `m.room.policy` with empty content, one durable state write on the
    /// room's lane.
    package func removePolicyServer(in room: RoomId) async -> AdminEditOutcome {
        do {
            let command = SetStateCommand(room: room, eventType: try EventType("m.room.policy"), stateKey: StateKey(""), content: JSONObject())
            let bound = try await echoBound()
            return await submit(command, lane: .serial(.room(room)), landing: .stateWrite(command, syncedAfter: bound))
        } catch {
            Log.ui.error("the policy server could not be removed: \(cases: error)")
            return .failed(.storage)
        }
    }

    // MARK: Support

    /// Reads `body` in one snapshot.
    private func read<Value: Sendable>(_ body: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Knowledge<Value>) async
        -> AdminStoreReading<Value>
    {
        do {
            return .read(try await readers.read(body).value)
        } catch {
            Log.ui.error("a room setting could not be read: \(cases: error)")
            return .storeUnreadable
        }
    }

    /// Queues `edit` as a shared-document edit on its document's lane, followed by its settlement or its document's echo.
    private func submit(_ edit: SharedDocumentEdit) async -> AdminEditOutcome {
        do {
            let keyed = try KeyedDocumentEdit(edit)
            let bound = try await echoBound()
            return await submit(EditSharedDocumentCommand(keyed), lane: keyed.lane, landing: .stateDocument(keyed, syncedAfter: bound))
        } catch {
            Log.ui.error("a room setting could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
    }

    /// The store's commit now, read before a command is recorded: the command's echo is an event that a sync response
    /// delivered and a later commit stored (`StateEchoes`), so an event stored before it, or stored later by pagination
    /// or a fetch, is never read as the echo.
    private func echoBound() async throws(StoreFailure) -> CommitSeq {
        try await readers.read { _ throws(StoreFailure) in }.version.commitSeq
    }

    /// Queues `payload` on `lane`, to be followed as `landing` says.
    private func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane, landing: CommandLanding) async -> AdminEditOutcome {
        do {
            let receipt = try await commands.submit(try RoomCommands.command(payload, lane: lane))
            return .queued(QueuedAdminChange(QueuedAdminCommand(intent: IntentID(receipt.id), landing: landing)))
        } catch {
            Log.ui.error("a room setting could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
    }
}

/// What reading a room setting from the account's store found.
nonisolated package enum AdminStoreReading<Value: Sendable>: Sendable {
    /// What the store knows.
    case read(Knowledge<Value>)
    /// The store could not be read now.
    case storeUnreadable
}

/// How a room-settings change ended at once.
nonisolated package enum AdminEditOutcome: Sendable, Equatable {
    /// Queued as these commands; `RoomSettingsAdmin.follow(_:)` answers once the server took or refused them.
    case queued(QueuedAdminChange)
    /// Refused before anything was queued.
    case refused(AdminEditRefusal)
    /// The store could not be read or could not take it, or a check's request failed.
    case failed(RoomAdminFailure)
}

/// Why a room-settings change was refused before anything was queued.
nonisolated package enum AdminEditRefusal: Error, Sendable, Equatable {
    /// A power-level edit the rules or the account's own power forbid.
    case permissions(PermissionRefusal)
    /// The room has no power-levels event to edit.
    case noPowerLevels
    /// An address change.
    case addresses(AddressRefusal)
    /// A server ACL edit.
    case serverACL(ServerACLRefusal)
    /// No user of the policy server has joined the room.
    case policyServerHasNoMember(ServerName)
}

/// The policy server setting Room Settings shows (owner decision 2).
nonisolated package enum PolicyServerSetting: Sendable, Equatable {
    /// The server does not advertise v1.18 and the room names no policy server, so the row is not shown.
    case notSupported
    /// The server does not advertise v1.18, but the room names this policy server: it shows read-only, with the note that
    /// this server does not check messages with it, and Set… and Remove are absent.
    case notCheckedByServer(PolicyServerNaming)
    /// The room's state cannot be read now.
    case notRead
    /// The setting, and whether the account may change it.
    case supported(PolicyServerState)
}

/// A room's policy server and whether the account may change it.
nonisolated package struct PolicyServerState: Sendable, Equatable {
    /// The policy server the room names, if any.
    package let current: RoomPolicyServer
    /// Whether Set… and Remove are offered.
    package let change: PolicyServerChange

    /// A state of its parts.
    package init(current: RoomPolicyServer, change: PolicyServerChange) {
        self.current = current
        self.change = change
    }
}

/// Whether the account may change a room's policy server.
nonisolated package enum PolicyServerChange: Sendable, Equatable {
    /// It may (or the room's rules are not known yet; the server decides).
    case changeable
    /// It may not: the setting is shown read-only.
    case readOnly
}

/// What one Room Settings change queued: its commands in the order they were recorded (one, or the main address's
/// clearing then an alias removal), each with what shows in the store that the server took it.
nonisolated package struct QueuedAdminChange: Sendable, Equatable {
    /// The command recorded first.
    private let first: QueuedAdminCommand
    /// The commands recorded after it, in order.
    private let rest: [QueuedAdminCommand]

    /// A change of one command.
    init(_ command: QueuedAdminCommand) {
        first = command
        rest = []
    }

    /// A change of `first` and then `rest`.
    private init(first: QueuedAdminCommand, rest: [QueuedAdminCommand]) {
        self.first = first
        self.rest = rest
    }

    /// Every command, in the order they were recorded.
    var commands: [QueuedAdminCommand] {
        [first] + rest
    }

    /// The command recorded last.
    var last: QueuedAdminCommand {
        rest.last ?? first
    }

    /// The commands recorded before the last, in order.
    var earlier: [QueuedAdminCommand] {
        Array(commands.dropLast())
    }

    /// The intent of the command recorded last, the one a caller names the change by: the owner imports commands in
    /// the order they were recorded, so once it is in the store every earlier command of the change is too.
    package var intent: IntentID {
        last.intent
    }

    /// This change followed by `next`'s commands.
    func then(_ next: QueuedAdminChange) -> QueuedAdminChange {
        QueuedAdminChange(first: first, rest: rest + next.commands)
    }
}

/// One queued command of a Room Settings change.
nonisolated struct QueuedAdminCommand: Sendable, Equatable {
    /// Its intent.
    let intent: IntentID
    /// What shows that the server took it.
    let landing: CommandLanding
}

/// What shows in the store that the server took a Room Settings command.
nonisolated enum CommandLanding: Sendable, Equatable {
    /// The intent itself: `sync.roomAdmin` keeps its succeeded rows.
    case intentState
    /// A `sync.editSharedDocument` edit's settlement, which deletes its row with its echo row, or its document's echo:
    /// an event sync delivered and a commit after the bound stored (`StateDocumentEditLanded`).
    case stateDocument(KeyedDocumentEdit, syncedAfter: CommitSeq)
    /// A `sync.setState` write's settlement, which deletes its row, or its key's echo: an event sync delivered and a
    /// commit after the bound stored (`StateWriteLanded`).
    case stateWrite(SetStateCommand, syncedAfter: CommitSeq)
}

/// A shared-document edit as the store shows it once the server took it (DC 13.2). Its settlement: the kind deletes the
/// succeeded row, and with it the edit's echo (`SharedDocumentPending.holdsEcho`), in the transaction that records the
/// `verify` step's read-back of the effect from the server, while a cancel or a dismissal deletes the intent alone; so
/// an edit known to have been imported and gone with its echo succeeded (a failure keeps its failed row), and one gone
/// with its echo still stored was withdrawn. Or its document's echo: the newest event of the document that a sync
/// response delivered and a commit after the edit's recording (`syncedAfter`) stored shows the edit's effect, read from
/// the stored events (`StateEchoes`). Never from the room's state, which may be older than the edit and already show a
/// removal's effect, or never take the echo from a server that computes `state_after` from a state older than its
/// timeline; and never from an event pagination or a fetch stored after the recording, which may be older than the event
/// stored before it. The echo decides for an edit no read found and whose import left no tombstone. A cancelled edit
/// whose echo row a later edit of the same document already pruned reads as settled. Room Settings edits only state
/// documents; any other document has no echo here.
nonisolated struct StateDocumentEditLanded: CommandEffect {
    /// The edit.
    let edit: KeyedDocumentEdit
    /// Its intent, whose echo row tells a settlement from a withdrawal.
    let intent: IntentID
    /// The store's commit when the edit was recorded: only an event a later commit stored can be its echo.
    let syncedAfter: CommitSeq

    /// Whether the document's echo, the newest event of it that sync delivered after `syncedAfter`, shows the edit's
    /// effect.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .state(let room, let type, let stateKey) = edit.key,
            let echo = try StateEchoes.newest(type.rawValue, stateKey: stateKey.rawValue, of: room, syncedAfter: syncedAfter, in: snapshot)
        else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: .present(echo))
    }

    /// Withdrawn while the edit's echo row is still stored (written with the intent at its import, so this holds however
    /// its import is known); settled once imported and gone with its echo row; not ended while not known to be imported.
    func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        if try SharedDocumentPending.holdsEcho(of: intent, in: snapshot) {
            return .withdrawn
        }
        switch reading {
        case .imported: return .settled
        case .notYetImported: return .notEnded
        }
    }
}

/// A `sync.setState` write as the store shows it once the server took it: the row stays awaiting its observation once
/// the server took the `PUT` (which the follower reads as accepted), and the kind deletes it once the store or a
/// read-back shows the event, so an imported write gone from the store succeeded (Room Settings offers no cancel of a
/// policy-server write, and a write is cancellable only before its request leaves). Or its echo: the newest event of its
/// key that a sync response delivered and a commit after the write's recording (`syncedAfter`) stored holds the written
/// content, member for member in any order, read from the stored events as `StateDocumentEditLanded` reads its
/// document's.
nonisolated struct StateWriteLanded: CommandEffect {
    /// The write.
    let write: SetStateCommand
    /// The store's commit when the write was recorded: only an event a later commit stored can be its echo.
    let syncedAfter: CommitSeq

    /// Whether the key's echo, the newest event of it that sync delivered after `syncedAfter`, holds the write's content.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard
            let echo = try StateEchoes.newest(
                write.eventType.rawValue, stateKey: write.stateKey.rawValue, of: write.room, syncedAfter: syncedAfter, in: snapshot)
        else {
            return false
        }
        return Self.same(.object(echo), .object(write.content))
    }

    /// Settled once imported, not ended before.
    func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        switch reading {
        case .imported: .settled
        case .notYetImported: .notEnded
        }
    }

    /// Whether `left` and `right` are the same JSON, object members compared by key whatever their order.
    private static func same(_ left: JSONValue, _ right: JSONValue) -> Bool {
        switch (left, right) {
        case (.object(let left), .object(let right)):
            let keys = Set(left.keys)
            guard keys == Set(right.keys), keys.count == left.members.count, keys.count == right.members.count else {
                return false
            }
            return keys.allSatisfy { key in
                guard let leftValue = left[key], let rightValue = right[key] else {
                    return false
                }
                return same(leftValue, rightValue)
            }
        case (.array(let left), .array(let right)):
            return left.count == right.count && zip(left, right).allSatisfy { same($0, $1) }
        case (.object, _), (.array, _), (.null, _), (.bool, _), (.number, _), (.string, _):
            return left == right
        }
    }
}
