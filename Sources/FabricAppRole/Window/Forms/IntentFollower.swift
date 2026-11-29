package import FabricCore
internal import FabricJSON
internal import FabricPresentation
package import FabricRuntime
package import FabricStore
internal import FabricSync
package import FabricUI
internal import FabricWork
internal import os

/// Follows an intent the window's command created, through the account's change feed: each commit the feed carries
/// reads the intent again, so the answer comes with the commit that made it, whichever process owns the store.
///
/// A creation names the room it made (`createdRoom(of:)`). Any other command ends as the server answered it
/// (`end(of:shownBy:imports:)`): accepted once the store shows the command's effect or the intent is past its request
/// (awaiting its observation, or kept as succeeded), failed with the server's refusal kept by its code, or withdrawn
/// when the intent was cancelled or removed before either. A kind that deletes its succeeded row before sync brings
/// the effect is read from what its settlement leaves (`CommandEffect.endWithoutRow(_:in:)`), once the intent is
/// known to have been imported. Neither returns while the intent waits or retries (offline, a lost answer, a parked
/// session), so a form stays in its waiting state until the server answered and the form's own limit bounds the wait;
/// both return when the calling task is cancelled, and the command then completes by itself.
///
/// ```swift
/// switch await follower.end(of: IntentID(receipt.id), shownBy: OwnDeparture(room: room, user: me)) { ... }
/// ```
nonisolated package struct IntentFollower: Sendable {
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed

    /// A follower over `readers` and `feed`.
    package init(readers: ReaderPool, feed: ChangeFeed) {
        self.readers = readers
        self.feed = feed
    }

    /// The room the creation intent `intent` (`sync.createRoom` or `sync.openDM`) made, or that it ended without one;
    /// returns `ended` when the calling task is cancelled.
    package func createdRoom(of intent: IntentID) async -> CreationEnd {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            switch await creation(of: intent) {
            case .created(let room): return .created(room)
            case .ended(let failure): return .ended(failure)
            case .running: break
            }
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
        }
        return .ended(.connection(.cancelled))
    }

    /// How the Delete (`sync.cancelOutgoing`) whose command is `command` ended for the outgoing `item`: `removed` once its
    /// row is gone or kept only as a cancelled upload's notice, `refused` once the command was imported and the row is
    /// still there (a request of it may already have left this Mac), `stoppedWaiting` when the calling task is cancelled.
    ///
    /// The command was imported once its `imported_command` tombstone is in the store or, read after it, it is no longer
    /// in `inbox`: the importer writes the tombstone, then deletes the inbox row, and prunes the tombstone only on a later
    /// pass once the row is gone, so the two together never miss an import a read of either alone could.
    package func discard(_ command: CommandID, of item: TransactionId, inbox: InboxWriter?) async -> DiscardEnd {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            let read = try? await readers.read { snapshot throws(StoreFailure) -> DiscardEnd in
                switch try OutgoingRows.record(of: item, in: snapshot) {
                case .noRow:
                    return .removed
                case .found(let record):
                    if case .withdrawn = record.phase {
                        return .removed
                    }
                    return try IntentRecords.wasImported(IntentID(command), in: snapshot) ? .refused : .stillQueued
                }
            }.value
            switch read {
            case .removed: return .removed
            case .refused: return .refused
            case .stillQueued:
                // No tombstone in this snapshot: a command already gone from the inbox was imported (its tombstone pruned).
                if let inbox, let entries = try? await inbox.entries(ofKind: InboxCommandKind(CancelOutgoingCommand.kind.rawValue)),
                    !entries.contains(where: { $0.command == command }), (try? await stillStored(item)) == true
                {
                    return .refused
                }
            case .stoppedWaiting, nil:
                break
            }
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
        }
        return .stoppedWaiting
    }

    /// Whether the outgoing `item` is still stored and not kept only as a cancelled upload's notice.
    private func stillStored(_ item: TransactionId) async throws(StoreFailure) -> Bool {
        try await readers.read { snapshot throws(StoreFailure) -> Bool in
            guard case .found(let record) = try OutgoingRows.record(of: item, in: snapshot) else {
                return false
            }
            if case .withdrawn = record.phase {
                return false
            }
            return true
        }.value
    }

    /// How the command whose intent is `intent` ended, `effect` telling from the store that the server took it (a
    /// kind whose succeeded rows are deleted leaves no other trace); `stoppedWaiting` when the calling task is
    /// cancelled first. `imports` says whether the caller already knows the command was imported (a command it
    /// recorded later was), which an intent without a row otherwise shows only by a read that found it or by its
    /// `imported_command` tombstone. For a command this caller submitted, `submittedIn` checks the inbox when neither
    /// survives. The importer removes the inbox entry only after committing the import, so a new snapshot can then
    /// read the result with the import known.
    package func end(
        of intent: IntentID, shownBy effect: some CommandEffect, imports: ImportKnowledge = .read,
        submittedIn: (command: CommandID, kind: InboxCommandKind, inbox: InboxWriter)? = nil
    ) async -> CommandEnd {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        var sighting: IntentSighting =
            switch imports {
            case .read: .notYetSeen
            case .known: .seen
            }
        while !Task.isCancelled {
            switch await progress(of: intent, shownBy: effect, sighting: sighting) {
            case .ended(let end): return end
            case .running(let seen): sighting = sighting.merged(with: seen)
            }
            if case .notYetSeen = sighting, let submittedIn,
                let entries = try? await submittedIn.inbox.entries(ofKind: submittedIn.kind),
                !entries.contains(where: { $0.command == submittedIn.command })
            {
                sighting = .seen
                continue
            }
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
        }
        return .stoppedWaiting
    }

    /// Where the creation stands in the store now.
    private func creation(of intent: IntentID) async -> CreationProgress {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> CreationProgress in
                switch try RoomCreations.room(of: intent, in: snapshot) {
                case .known(let room):
                    return .created(room)
                case .confirmedAbsent, .unknown, .unavailable:
                    guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) else {
                        return .running
                    }
                    switch header.state {
                    case .failed: return .ended(Self.failure(of: header.terminalReason, limit: header.refusalLimit))
                    case .cancelled: return .ended(.connection(.cancelled))
                    case .parked where header.parkReason == .known(.noConnection):
                        // Held after an hour without a connection: nothing was made, and nothing will be by itself.
                        return .ended(.heldNoConnection)
                    case .pending, .awaitingObservation, .parked, .succeeded: return .running
                    }
                }
            }.value
        } catch {
            Log.ui.error("a creation could not be read: \(cases: error)")
            return .running
        }
    }

    /// Where the command stands in the store now; `sighting` says whether an earlier read found its intent (or the
    /// caller knows it was imported), so an intent gone without its effect is told from one not yet imported.
    private func progress(of intent: IntentID, shownBy effect: some CommandEffect, sighting: IntentSighting) async -> CommandProgress {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> CommandProgress in
                if try effect.holds(in: snapshot) {
                    return .ended(.accepted)
                }
                guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) else {
                    let reading: ImportReading =
                        switch sighting {
                        case .seen: .imported
                        case .notYetSeen: try IntentRecords.wasImported(intent, in: snapshot) ? .imported : .notYetImported
                        }
                    switch try effect.endWithoutRow(reading, in: snapshot) {
                    case .settled: return .ended(.accepted)
                    case .withdrawn: return .ended(.withdrawn)
                    case .notEnded: return .running(sighting)
                    }
                }
                switch header.state {
                case .failed: return .ended(.failed(Self.failure(of: header.terminalReason, limit: header.refusalLimit)))
                case .cancelled: return .ended(.withdrawn)
                case .awaitingObservation, .succeeded: return .ended(.accepted)
                case .pending, .parked: return .running(.seen)
                }
            }.value
        } catch {
            Log.ui.error("a command's intent could not be read: \(cases: error)")
            return .running(.notYetSeen)
        }
    }

    /// What a failed intent's terminal reason tells the user: the server's refusal keeps its code, and an account limit
    /// the facts the work kept (C-303); a reason the store lost or this build cannot read is a fault inside Fabric.
    private static func failure(of reason: ReasonColumn<TerminalReason>, limit: RefusalLimit?) -> RoomAdminFailure {
        switch reason {
        case .known(let reason): RoomAdminFailure(reason, limit: limit)
        case .absent, .unreadable: .connection(.internalFault)
        }
    }
}

/// Removes a failed intent of a serial lane once its failure was read for the user (C54, as EI 1.34's operations do): the
/// window says what the server refused and offers no Retry (another attempt is a new command), so a failed head left in
/// the room's lane would hold every later send and membership change of the room behind it, invisibly (a membership
/// change has no row in the timeline to retry or cancel). Only the owner can remove it; while another process owns the
/// account the removal is logged and the failed head waits for the next cancel, as any failed head does.
nonisolated package struct FailedIntentDismissal: Sendable {
    /// The account's owner, when this process owns it.
    private let owner: OwnerAccess

    /// A dismissal through `owner`.
    package init(owner: OwnerAccess) {
        self.owner = owner
    }

    /// Removes the failed intent `intent`; an intent that is no longer failed is left alone.
    package func dismiss(_ intent: IntentID) async {
        guard let runtime = await owner.runtime() else {
            Log.ui.notice("a failed command stays queued until its owner removes it: the account is owned elsewhere")
            return
        }
        let control = IntentControl(kinds: runtime.kinds)
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                guard case .found(let header) = try IntentRecords.header(of: intent, in: txn), header.state == .failed else {
                    return
                }
                _ = try control.cancel(intent, in: &txn)
            }
        } catch {
            Log.ui.error("a failed command could not be removed: \(cases: error)")
        }
    }
}

/// What the store shows once the server took a command, read in the same snapshot as its intent: the follower needs it
/// for kinds whose succeeded rows are deleted, where the intent alone cannot tell a success from a cancellation.
nonisolated package protocol CommandEffect: Sendable {
    /// Whether `snapshot` shows the effect.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool
    /// What it means that `snapshot`, which does not show the effect, holds no row of the intent, which `reading`
    /// says was imported or not yet: for an effect the kind writes in the transaction that settles the intent, an
    /// imported intent gone without it was withdrawn, and one not yet imported still waits in the inbox; a kind that
    /// deletes its succeeded row before sync brings the effect reads what its settlement leaves
    /// (`StateDocumentEditLanded`, `StateWriteLanded`).
    func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd
}

nonisolated extension CommandEffect {
    /// Withdrawn once imported: the effect is written with the settlement, so a settled intent without it was
    /// cancelled or removed; not ended while not yet imported.
    package func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        switch reading {
        case .imported: .withdrawn
        case .notYetImported: .notEnded
        }
    }
}

/// Whether a command whose intent has no row was imported.
nonisolated package enum ImportReading: Sendable, Equatable {
    /// A read found its intent, its `imported_command` tombstone is stored, or the caller knows it was imported.
    case imported
    /// Nothing shows it: it may still wait in the inbox (or its tombstone was pruned by a later import pass).
    case notYetImported
}

/// What the caller of `IntentFollower.end(of:shownBy:imports:)` knows of a command's import.
nonisolated package enum ImportKnowledge: Sendable, Equatable {
    /// Nothing: the store's reads tell.
    case read
    /// It was imported: the owner imports commands in the order they were recorded, and one recorded after it was.
    case known
}

/// What a command whose intent has no row, and whose effect the store does not show, ended as.
nonisolated package enum RowlessEnd: Sendable, Equatable {
    /// Its kind settled it as a success: the server took it, and sync's echo of it may still be to come.
    case settled
    /// It was cancelled or removed before the server took it.
    case withdrawn
    /// Not yet: the command may still wait in the inbox.
    case notEnded
}

/// The user's own leave or declined invite: the room's row records the account as gone (left, or banned meanwhile),
/// which `sync.membership` writes in the transaction that records the server's answer (DC 9.1).
nonisolated package struct OwnDeparture: CommandEffect {
    /// The room left.
    package let room: RoomId
    /// The account's user.
    package let user: UserId

    /// The departure of `user` from `room`.
    package init(room: RoomId, user: UserId) {
        self.room = room
        self.user = user
    }

    /// Whether the store shows the account gone from the room.
    package func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        switch try RoomFacts(account: user).ownMembership(of: room, in: snapshot) {
        case .known(.left), .known(.banned): true
        case .known(.joined), .known(.invited), .known(.knocked), .known(.outsider), .unknown, .unavailable, .confirmedAbsent: false
        }
    }
}

/// The user's own forget of a conversation the account is no longer in (Forget is offered only over one): `sync.membership`
/// deletes the succeeded intent in the transaction that records the server's answer, and there ends the room's hold and
/// schedules the room's history for deletion (DC 10.5, DC 16 "Forgotten rooms"). While the intent is stored its state
/// decides, so a hold that ends otherwise (a membership that brings the room back) does not end a forget the server has
/// not answered. Without a row, the hold alone is evidence only for a room that was held when the forget was
/// submitted: a room the account left on another device, or opened from a link or a search, has no hold before the
/// forget as after it, and a forget still waiting in the command inbox has no intent row either. For such a room the
/// forget took effect once the settlement's mark for the room's history is stored, or once the intent was seen
/// (imported) and is gone with the room not held; until then it has not ended.
nonisolated package struct RoomForgotten: CommandEffect {
    /// The room forgotten.
    package let room: RoomId
    /// The account's user, whose store is read.
    package let user: UserId
    /// The forget's intent.
    package let intent: IntentID
    /// Whether the room was held when the forget was submitted.
    package let start: ForgetStart

    /// The forget of `room` by the account of `user`, recorded as `intent` over a room `start` says was held or not.
    package init(room: RoomId, user: UserId, intent: IntentID, start: ForgetStart) {
        self.room = room
        self.user = user
        self.intent = intent
        self.start = start
    }

    /// Whether `room`'s hold, read in `snapshot`, makes a forget of it start held.
    package static func start(of room: RoomId, user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ForgetStart {
        if case .notHeld = try RoomFacts(account: user).hold(of: room, in: snapshot) {
            return .notHeld
        }
        return .held
    }

    /// Whether the store holds no row of the forget's intent and shows its settlement: the room's hold gone for a room
    /// that was held, the mark scheduling the room's history for deletion for one that was not.
    package func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        if case .found = try IntentRecords.header(of: intent, in: snapshot) {
            return false
        }
        switch start {
        case .held:
            if case .notHeld = try RoomFacts(account: user).hold(of: room, in: snapshot) {
                return true
            }
            return false
        case .notHeld:
            return try ForgottenRooms.isScheduled(room, in: snapshot)
        }
    }

    /// An imported forget gone from the store took effect when the room is not held, and was withdrawn while it still
    /// is; one not yet imported may still wait in the inbox.
    package func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        guard case .imported = reading else {
            return .notEnded
        }
        guard case .notHeld = try RoomFacts(account: user).hold(of: room, in: snapshot) else {
            return .withdrawn
        }
        return .settled
    }
}

/// Whether the room a forget names was held when the forget was submitted.
nonisolated package enum ForgetStart: Sendable, Equatable {
    /// The room list held it (removed or banned).
    case held
    /// It had no hold (left on another device, or opened from a link or a search).
    case notHeld
}

/// An invitation the account sent: the invitee's member event in the store states `invite`, or `join` for an invitee
/// who already accepted. The inviter answers someone the store shows invited or joined before it submits, so either
/// appears only after the command.
nonisolated package struct MemberInvited: CommandEffect {
    /// The room.
    package let room: RoomId
    /// The person invited.
    package let invitee: UserId
    /// The account's user, whose store is read.
    package let account: UserId

    /// The invitation of `invitee` to `room` by the account of `account`.
    package init(room: RoomId, invitee: UserId, account: UserId) {
        self.room = room
        self.invitee = invitee
        self.account = account
    }

    /// Whether the store shows the invitee invited or joined.
    package func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .content(let content) = try RoomFacts(account: account).state("m.room.member", stateKey: invitee.rawValue, of: room, in: snapshot)
        else {
            return false
        }
        let membership = try? content.decode(String.self, at: "membership")
        return membership == "invite" || membership == "join"
    }
}

/// A command that leaves nothing the store shows (a report): its kind keeps succeeded rows, so the intent alone says
/// how it ended.
nonisolated package struct IntentStateOnly: CommandEffect {
    /// The effect of a command whose intent says it all.
    package init() {}

    /// Never: the intent's state decides.
    package func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        false
    }
}

/// How a creation ended.
nonisolated package enum CreationEnd: Sendable, Equatable {
    /// The room exists.
    case created(RoomId)
    /// The creation failed, was cancelled, or nobody waits any more.
    case ended(RoomAdminFailure)
}

/// How a followed command ended.
nonisolated package enum CommandEnd: Sendable, Equatable {
    /// The server took it.
    case accepted
    /// It failed for good; the server's refusal keeps its code.
    case failed(RoomAdminFailure)
    /// It was cancelled or removed before the server took it.
    case withdrawn
    /// Nobody waits any more; the command still completes by itself.
    case stoppedWaiting
}

/// Where a creation stands.
nonisolated private enum CreationProgress: Sendable {
    /// The room exists.
    case created(RoomId)
    /// The intent failed or was cancelled.
    case ended(RoomAdminFailure)
    /// Not imported yet, or still running.
    case running
}

/// Where a followed command stands.
nonisolated private enum CommandProgress: Sendable {
    /// It ended.
    case ended(CommandEnd)
    /// It still runs, or is not imported yet; the sighting says which this read found.
    case running(IntentSighting)
}

/// Whether a read found the command's intent.
nonisolated private enum IntentSighting: Sendable {
    /// An earlier read found the intent row.
    case seen
    /// No read found it yet: the command may still wait in the inbox.
    case notYetSeen

    /// This sighting after a read that found `other`.
    func merged(with other: IntentSighting) -> IntentSighting {
        switch (self, other) {
        case (.seen, _), (_, .seen): .seen
        case (.notYetSeen, .notYetSeen): .notYetSeen
        }
    }
}

/// How a Delete of an outgoing item ended (`IntentFollower.discard(_:of:inbox:)`).
package enum DiscardEnd: Sendable, Equatable {
    /// The item left the queue: nothing of it reaches the server.
    case removed
    /// The queue refused it: a request of the item may already have reached the server, so it stays and goes on.
    case refused
    /// The caller stopped waiting.
    case stoppedWaiting
    /// Not known yet: the item is stored and its Delete may not be imported (the follower's own reading).
    case stillQueued
}

/// What the person chose for a held room act.
package enum HeldActChoice: Sendable, Equatable {
    /// Do it once more, with a new hour.
    case tryAgain
    /// Drop it: it is never done.
    case drop
}

/// Try Again and Delete of a room act held for want of a connection (DESIGN 3.12.3), written by the account's owner as
/// `FailedIntentDismissal` writes: only an intent still held is touched. Try Again reopens it (`IntentControl.reopen`, its
/// hour starting again when the engine next looks); Delete removes it (`IntentControl.dismiss`), so it is never done.
/// Delete of a held Turn On keeps the room unencrypted (`FailedEncryptionChange.dropHeldChange`).
/// Delete of an act still waiting behind another live intent in its room withdraws it (`IntentControl.withdraw`).
/// While another process owns the account the answer is logged and the act stays.
nonisolated package struct HeldActAnswers: Sendable {
    /// The account's owner, when this process owns it.
    private let owner: OwnerAccess

    /// Answers through `owner`.
    package init(owner: OwnerAccess) {
        self.owner = owner
    }

    /// Applies `choice` to the held intent `intent`.
    package func answer(_ intent: IntentID, _ choice: HeldActChoice) async {
        guard let runtime = await owner.runtime() else {
            Log.ui.notice("a held act stays held until its owner answers it: the account is owned elsewhere")
            return
        }
        let control = IntentControl(kinds: runtime.kinds)
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                guard case .found(let header) = try IntentRecords.header(of: intent, in: txn) else {
                    return
                }
                guard OutgoingHeld.isHeld(header) else {
                    // A room act still waiting behind something not sent: Delete takes it back while it is pending.
                    if case .drop = choice, header.state == .pending {
                        _ = try control.withdraw(intent, in: &txn)
                    }
                    return
                }
                switch choice {
                case .tryAgain: _ = try control.reopen(intent, in: &txn)
                case .drop:
                    // Drop on a held Turn On keeps the room unencrypted exactly as Keep Unencrypted does (DC 9.4).
                    guard try !FailedEncryptionChange.dropHeldChange(intent, control: control, in: &txn) else {
                        return
                    }
                    _ = try control.dismiss(intent, in: &txn)
                }
            }
        } catch {
            Log.ui.error("a held act could not be answered: \(cases: error)")
        }
    }
}

/// What a discard reads of an inbox entry.
nonisolated extension InboxEntry {
    /// The command of the entry, readable or not.
    fileprivate var command: CommandID {
        switch self {
        case .readable(let row): row.id
        case .unreadable(_, let id, _): id
        }
    }
}
