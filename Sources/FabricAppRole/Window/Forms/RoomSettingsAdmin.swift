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
/// A shared-document edit and a `sync.setState` write delete their succeeded rows, so each is followed by what the store
/// then shows (`StateDocumentEditLanded`, `StateWriteLanded`), never by the row alone, which would read a success as a
/// withdrawal.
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

    /// How the change queued as `change` ended: each of its commands followed in the order they were recorded, the
    /// first that did not end accepted deciding; accepted once the server took every one.
    package func follow(_ change: QueuedAdminChange) async -> CommandEnd {
        for command in change.commands {
            let end: CommandEnd
            switch command.landing {
            case .intentState:
                end = await follower.end(of: command.intent, shownBy: IntentStateOnly())
            case .stateDocument(let edit):
                end = await follower.end(of: command.intent, shownBy: StateDocumentEditLanded(edit: edit, intent: command.intent, user: user))
            case .stateWrite(let write):
                end = await follower.end(of: command.intent, shownBy: StateWriteLanded(write: write, user: user))
            }
            guard end == .accepted else {
                return end
            }
        }
        return .accepted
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

    /// Removes `alias` from the directory. When it is the room's main address, the main address is cleared first (an
    /// edit of `m.room.canonical_alias` queued before the removal, and followed with it), so the room never names a
    /// deleted address.
    package func removeAlias(_ alias: RoomAlias, from room: RoomId) async -> AdminEditOutcome {
        var clearing: QueuedAdminChange?
        if case .read(.known(let addresses)) = await addresses(of: room), addresses.main == alias {
            switch await editAddresses(.clearMain, in: room) {
            case .queued(let change): clearing = change
            case .refused(let refusal): return .refused(refusal)
            case .failed: break
            }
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
    package func policyServer(of room: RoomId, capabilities: AccountCapabilities) async -> PolicyServerSetting {
        guard case .known(let versions) = capabilities.versions, versions.advertises(atLeast: MatrixVersion(major: 1, minor: 18)) else {
            return .notSupported
        }
        let user = user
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
            return await submit(designation, lane: .serial(.room(room)), landing: .stateWrite(designation))
        } catch {
            return .failed(.storage)
        }
    }

    /// Removes the room's policy server at once: `m.room.policy` with empty content, one durable state write on the
    /// room's lane.
    package func removePolicyServer(in room: RoomId) async -> AdminEditOutcome {
        do {
            let command = SetStateCommand(room: room, eventType: try EventType("m.room.policy"), stateKey: StateKey(""), content: JSONObject())
            return await submit(command, lane: .serial(.room(room)), landing: .stateWrite(command))
        } catch {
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
            Log.ui.error("a room setting could not be read: \(String(describing: error), privacy: .public)")
            return .storeUnreadable
        }
    }

    /// Queues `edit` as a shared-document edit on its document's lane, followed by what its document then shows.
    private func submit(_ edit: SharedDocumentEdit) async -> AdminEditOutcome {
        do {
            let keyed = try KeyedDocumentEdit(edit)
            return await submit(EditSharedDocumentCommand(keyed), lane: keyed.lane, landing: .stateDocument(keyed))
        } catch {
            return .failed(.storage)
        }
    }

    /// Queues `payload` on `lane`, to be followed as `landing` says.
    private func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane, landing: CommandLanding) async -> AdminEditOutcome {
        do {
            let receipt = try await commands.submit(try RoomCommands.command(payload, lane: lane))
            return .queued(QueuedAdminChange(QueuedAdminCommand(intent: IntentID(receipt.id), landing: landing)))
        } catch {
            Log.ui.error("a room setting could not be recorded: \(String(describing: error), privacy: .public)")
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
    /// The server does not advertise v1.18, so the row is not shown.
    case notSupported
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

    /// The intent of the command recorded last, the one a caller names the change by: the owner imports commands in
    /// the order they were recorded, so once it is in the store every earlier command of the change is too.
    package var intent: IntentID {
        (rest.last ?? first).intent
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
    /// The edit's effect in the synced copy of its state document (`sync.editSharedDocument` deletes its succeeded rows).
    case stateDocument(KeyedDocumentEdit)
    /// The written content at the write's state key (`sync.setState` deletes its succeeded rows).
    case stateWrite(SetStateCommand)
}

/// A shared-document edit of a room's state, as the store shows it once the server took it: the synced copy of its
/// document has the edit's effect (`SharedDocumentMerge.isEffectPresent`, the rule the kind's own `verify` applies to
/// the server's copy), or the kind settled it. The succeeded row is deleted in the transaction that settles it, with
/// its echo and before sync brings the server's copy, so an intent a read found and that is gone with its echo
/// (`SharedDocumentPending.holdsEcho`) succeeded, while one gone with its echo still stored was cancelled or removed. A
/// cancelled edit whose echo a later edit of the same document already pruned reads as settled. Room Settings edits
/// only state documents; any other document is never shown here.
nonisolated struct StateDocumentEditLanded: CommandEffect {
    /// The edit.
    let edit: KeyedDocumentEdit
    /// Its intent, whose echo tells a settlement from a withdrawal.
    let intent: IntentID
    /// The account's user, whose store is read.
    let user: UserId

    /// Whether the synced copy of the edit's state document shows its effect.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .state(let room, let type, let stateKey) = edit.key else {
            return false
        }
        let latest: LatestDocument
        switch try RoomFacts(account: user).state(type.rawValue, stateKey: stateKey.rawValue, of: room, in: snapshot) {
        case .content(let view):
            guard let object = try? JSONObject(json: view) else {
                return false
            }
            latest = .present(object)
        case .absent(.confirmed):
            latest = .absent
        case .absent(.unknown):
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: latest)
    }

    /// Withdrawn while the edit's echo is still stored (written with the intent at its import, so this holds whether
    /// or not a read found the row). Gone with its echo after a read found the row, the kind settled it, and only a
    /// success leaves no failed row: settled, without waiting for sync's echo, which a server can deliver late or, in
    /// a `state_after` it computed from a state older than its timeline, never. Never found and gone with its echo, it
    /// may still wait in the inbox: not ended, and the synced effect decides.
    func endWithoutRow(after sighting: IntentSighting, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        if try SharedDocumentPending.holdsEcho(of: intent, in: snapshot) {
            return .withdrawn
        }
        switch sighting {
        case .seen: return .settled
        case .notYetSeen: return .notEnded
        }
    }
}

/// A `sync.setState` write as the store shows it once the server took it: the write's state key holds the written
/// content, member for member in any order. The kind deletes its succeeded row, also after a read-back that confirmed
/// the write before sync brought it, so a gone intent awaits the effect; a write cancelled before it was sent waits
/// until the caller stops.
nonisolated struct StateWriteLanded: CommandEffect {
    /// The write.
    let write: SetStateCommand
    /// The account's user, whose store is read.
    let user: UserId

    /// Whether the write's state key holds its content.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        let reading = try RoomFacts(account: user).state(write.eventType.rawValue, stateKey: write.stateKey.rawValue, of: write.room, in: snapshot)
        guard case .content(let view) = reading, let stored = try? JSONObject(json: view) else {
            return false
        }
        return Self.same(.object(stored), .object(write.content))
    }

    /// Not ended: no store trace tells a settled write from a cancelled one, so the effect is waited for.
    func endWithoutRow(after sighting: IntentSighting, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        .notEnded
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
