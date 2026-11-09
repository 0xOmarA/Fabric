package import FabricCore
internal import FabricJSON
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

    /// How the command whose intent is `intent` ended, `effect` telling from the store that the server took it (a
    /// kind whose succeeded rows are deleted leaves no other trace); `stoppedWaiting` when the calling task is
    /// cancelled first. `imports` says whether the caller already knows the command was imported (a command it
    /// recorded later was), which an intent without a row otherwise shows only by a read that found it or by its
    /// `imported_command` tombstone.
    package func end(of intent: IntentID, shownBy effect: some CommandEffect, imports: ImportKnowledge = .read) async -> CommandEnd {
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
                    case .failed: return .ended(Self.failure(of: header.terminalReason))
                    case .cancelled: return .ended(.connection(.cancelled))
                    case .pending, .awaitingObservation, .parked, .succeeded: return .running
                    }
                }
            }.value
        } catch {
            Log.ui.error("a creation could not be read: \(String(describing: error), privacy: .public)")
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
                case .failed: return .ended(.failed(Self.failure(of: header.terminalReason)))
                case .cancelled: return .ended(.withdrawn)
                case .awaitingObservation, .succeeded: return .ended(.accepted)
                case .pending, .parked: return .running(.seen)
                }
            }.value
        } catch {
            Log.ui.error("a command's intent could not be read: \(String(describing: error), privacy: .public)")
            return .running(.notYetSeen)
        }
    }

    /// What a failed intent's terminal reason tells the user: the server's refusal keeps its code; a reason the store
    /// lost or this build cannot read is a fault inside Fabric.
    private static func failure(of reason: ReasonColumn<TerminalReason>) -> RoomAdminFailure {
        switch reason {
        case .known(let reason): RoomAdminFailure(reason)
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
            Log.ui.error("a failed command could not be removed: \(String(describing: error), privacy: .public)")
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
        case .known(.joined), .known(.invited), .known(.knocked), .unknown, .unavailable, .confirmedAbsent: false
        }
    }
}

/// The user's own forget of a held room (Forget is offered only over one): `sync.membership` deletes the succeeded
/// intent in the transaction that records the server's answer, and ends the room's hold there (DC 10.5). So the forget
/// took effect once the store holds neither its intent nor the room's hold, however late the follower reads: the
/// import's tombstone, which would tell an imported intent from one still in the inbox, is pruned by a later import
/// pass. While the intent is stored its state decides, so a hold that ends otherwise (a membership that brings the
/// room back) does not end a forget the server has not answered; an imported forget gone while the room is still held
/// was withdrawn.
nonisolated package struct RoomForgotten: CommandEffect {
    /// The room forgotten.
    package let room: RoomId
    /// The account's user, whose store is read.
    package let user: UserId
    /// The forget's intent.
    package let intent: IntentID

    /// The forget of `room` by the account of `user`, recorded as `intent`.
    package init(room: RoomId, user: UserId, intent: IntentID) {
        self.room = room
        self.user = user
        self.intent = intent
    }

    /// Whether the store holds neither the forget's intent nor the room's hold.
    package func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .notHeld = try RoomFacts(account: user).hold(of: room, in: snapshot) else {
            return false
        }
        if case .found = try IntentRecords.header(of: intent, in: snapshot) {
            return false
        }
        return true
    }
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
