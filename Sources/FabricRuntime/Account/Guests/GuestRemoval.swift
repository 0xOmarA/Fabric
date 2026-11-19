package import FabricAccount
package import FabricCore
package import FabricStore
internal import os

/// Removing a guest account (EI 1.36 "Removal during an upgrade", "Old session data"; ES 1.4.7), app only: the entry the
/// Accounts pane's model calls before the logout journal, and FabricHost's `removeAccount` control line.
///
/// - While an upgrade attempt or its recovery runs in the app (the guest's `GuestUpgradeQueue` is busy) removal is
///   unavailable ("Creating your account…").
/// - While the upgrade is unresolved (the store holds a `guest_upgrade` row and no `active` row replaces the guest), the
///   confirmation uses the interrupted-upgrade sentence and offers no "Leave conversations". On confirmation a row still
///   `creating` that replaces the guest is resolved first by EI 1.9's rule (never an `active` one): a committed creation
///   is finished, which means the upgrade had completed, and nothing is removed; an uncommitted one is undone; one whose
///   store cannot be read is left for the next launch and the removal goes on. Only then the journal is entered, with no
///   leaves, since the guest's token may already act for the full account.
/// - A guest an `active` row replaces is that account's old session data: no "Leave conversations", no resolution step.
/// - An `active` guest without an upgrade row offers "Leave conversations", on by default: kept on, the journal leaves
///   every room the store holds as joined or invited after the wipe.
/// - A `softLoggedOut` or `retired` guest offers only removal, without the checkbox.
///
/// ```swift
/// switch await removal.confirmation(of: guest) { case .guest: showCheckbox() ... }
/// let outcome = await removal.remove(guest, consent: consent, leaveConversations: true)
/// ```
package struct GuestRemoval: Sendable {
    /// The process's environment.
    private let environment: RuntimeEnvironment
    /// The app's logout journal.
    private let journal: RegistryJournalRunner
    /// The read of the rooms "Leave conversations" leaves.
    private let roomReads: GuestRoomReads
    /// Runs once `remove` found no upgrade work of the guest running, before it takes the guest's queue; nothing in the
    /// app. Tests start an upgrade here, as a second sheet of the person would.
    package var afterAvailabilityCheck: @Sendable (AccountKey) async -> Void = { _ in }

    /// A removal over `environment`'s registry entering `journal`, reading a guest's rooms with `roomReads` (its store's
    /// own read when none is given).
    package init(environment: RuntimeEnvironment, journal: RegistryJournalRunner, roomReads: GuestRoomReads? = nil) {
        self.environment = environment
        self.journal = journal
        self.roomReads = roomReads ?? .store(of: environment)
    }

    /// What the confirmation of `guest`'s removal says and offers.
    package func confirmation(of guest: AccountKey) async -> GuestRemovalConfirmation {
        guard !(await environment.guestUpgrades.isRunning(guest)) else {
            return .unavailable
        }
        switch await standing(of: guest) {
        case .notAGuest: return .notAGuest
        case .oldSession(let user): return .oldSession(replacedBy: user)
        case .unresolvedUpgrade: return .interruptedUpgrade
        case .active: return .guest(leaveConversations: .offered)
        case .ended: return .endedGuest
        }
    }

    /// Removes `guest` with the user's `consent`, leaving its rooms when `leaveConversations` is on and offered. It runs
    /// as the guest's work in its `GuestUpgradeQueue`: an upgrade or a completion asked for after the availability check
    /// runs to its end first, or waits until the removal entered the journal, so the two never decide about the guest at
    /// once (EI 1.36).
    package func remove(_ guest: AccountKey, consent: DestructiveConsent, leaveConversations: Bool) async -> GuestRemovalOutcome {
        guard !(await environment.guestUpgrades.isRunning(guest)) else {
            return .unavailable
        }
        await afterAvailabilityCheck(guest)
        return await environment.guestUpgrades.run(for: guest) { () async -> GuestRemovalOutcome in
            await removeInQueue(guest, consent: consent, leaveConversations: leaveConversations)
        }
    }

    /// `remove`'s work, in the guest's queue.
    private func removeInQueue(_ guest: AccountKey, consent: DestructiveConsent, leaveConversations: Bool) async -> GuestRemovalOutcome {
        let leaves: [RoomId]
        switch await standing(of: guest) {
        case .notAGuest:
            return .notAGuest
        case .oldSession, .ended:
            leaves = []
        case .unresolvedUpgrade:
            switch await resolveReplacingCreation(of: guest) {
            case .finished(let replacing): return .upgradeFinished(replacing)
            case .goOn: leaves = []
            case .unread(let failure):
                Log.identity.error("a guest's removal could not read the registry for a creation replacing it: \(cases: failure)")
                return .failed(.registry(failure))
            }
        case .active:
            guard leaveConversations else {
                leaves = []
                break
            }
            do throws(StoreFailure) {
                leaves = try await roomReads.rooms(of: guest)
            } catch {
                // Leaving nothing would leave the guest a member of every room for good, since nothing can sign it in
                // again (audit once-and-order-4, B-9): the removal does not start, and the person can try again.
                Log.identity.error("a guest's conversations could not be read; its removal does not start: \(cases: error)")
                return .conversationsUnreadable(error)
            }
        }
        do throws(LogoutStartFailure) {
            let row = try await journal.beginGuestLogout(guest, consent: consent, leaves: leaves)
            return .removalStarted(row)
        } catch {
            Log.identity.error("a guest's removal could not start: \(cases: error)")
            return .failed(error)
        }
    }

    /// Where `guest` stands for its removal.
    private func standing(of guest: AccountKey) async -> GuestStanding {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await environment.registry.accounts()
        } catch {
            return .ended
        }
        guard let row = rows.first(where: { $0.key == guest }), case .guest = row.access else {
            return .notAGuest
        }
        if let replacing = rows.first(where: { $0.replaces == .replacing(guest) && $0.stage == .active }) {
            return .oldSession(replacing.userId)
        }
        let journal = try? await GuestStoreReads(paths: environment.paths, profile: environment.role.connectionProfile).journal(of: guest)
        if case .found = journal {
            return .unresolvedUpgrade
        }
        switch row.stage {
        case .softLoggedOut(.upgradeInterrupted): return .unresolvedUpgrade
        case .active: return .active
        case .creating, .softLoggedOut, .retired, .loggingOut, .unknown: return .ended
        }
    }

    /// Resolves a `creating` row that replaces `guest` (EI 1.9's rule; never an `active` one); a registry that cannot
    /// be read resolves nothing and stops the removal, since a creation replacing the guest may be there unseen.
    private func resolveReplacingCreation(of guest: AccountKey) async -> ReplacingResolution {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await environment.registry.accounts()
        } catch {
            return .unread(error)
        }
        let creating = rows.first { row in
            guard case .creating = row.stage else {
                return false
            }
            return row.replaces == .replacing(guest)
        }
        guard let replacing = creating else {
            return .goOn
        }
        switch await environment.creationRecovery.resolve(replacing.key) {
        case .finished:
            Log.identity.notice("removing a guest finished its new device's creation: the upgrade had completed")
            return .finished(replacing.key)
        case .undone, .left, .notCreating, .failed:
            return .goOn
        }
    }


}

/// What a guest's removal confirmation says and offers (ES 1.4.7).
package enum GuestRemovalConfirmation: Sendable, Equatable {
    /// An upgrade attempt or its recovery runs: Remove is disabled ("Creating your account…").
    case unavailable
    /// An `active` guest: the guest account cannot be signed into again; "Leave conversations" is offered, on by default.
    case guest(leaveConversations: LeaveConversationsOffer)
    /// The upgrade is unresolved: the interrupted-upgrade sentence, no checkbox.
    case interruptedUpgrade
    /// The old guest session of the account an `active` row holds: its own sentence, no checkbox.
    case oldSession(replacedBy: UserId)
    /// A `softLoggedOut` or `retired` guest: removal only, without the checkbox.
    case endedGuest
    /// The account is not a guest's: the member removal applies.
    case notAGuest
}

/// Whether "Leave conversations" is offered.
package enum LeaveConversationsOffer: Sendable, Equatable {
    /// Offered, on by default.
    case offered
}

/// How a guest's removal ended.
package enum GuestRemovalOutcome: Sendable, Equatable {
    /// The journal was entered; the row shows its stage.
    case removalStarted(RegisteredAccount)
    /// The upgrade had completed on another device: the new account's row became `active` and nothing was removed.
    case upgradeFinished(AccountKey)
    /// An upgrade attempt or its recovery runs.
    case unavailable
    /// The account is not a guest's.
    case notAGuest
    /// The journal could not be entered.
    case failed(LogoutStartFailure)
    /// "Leave conversations" was asked for and the guest's rooms could not be read: nothing was removed or left, so the
    /// person can try again.
    case conversationsUnreadable(StoreFailure)
}

/// Reads the rooms a guest's store holds as joined or invited, which "Leave conversations" leaves.
package struct GuestRoomReads: Sendable {
    /// The read.
    private let read: @Sendable (AccountKey) async throws(StoreFailure) -> [RoomId]

    /// A reader over `read`.
    package init(_ read: @escaping @Sendable (AccountKey) async throws(StoreFailure) -> [RoomId]) {
        self.read = read
    }

    /// The guest store's own read in `environment`.
    package static func store(of environment: RuntimeEnvironment) -> GuestRoomReads {
        GuestRoomReads { guest throws(StoreFailure) in
            try await GuestStoreReads(paths: environment.paths, profile: environment.role.connectionProfile).joinedOrInvitedRooms(of: guest)
        }
    }

    /// The rooms of `guest`.
    func rooms(of guest: AccountKey) async throws(StoreFailure) -> [RoomId] {
        try await read(guest)
    }
}

/// Where a guest stands for its removal.
private enum GuestStanding {
    /// Not a guest.
    case notAGuest
    /// An `active` row of this user replaces it.
    case oldSession(UserId)
    /// Its upgrade is unresolved.
    case unresolvedUpgrade
    /// An `active` guest without an upgrade row.
    case active
    /// Soft logged out or retired.
    case ended
}

/// What resolving the replacing creation did.
private enum ReplacingResolution {
    /// The creation was finished: the upgrade completed.
    case finished(AccountKey)
    /// The removal goes on.
    case goOn
    /// The registry could not be read: the removal stops, saying so.
    case unread(RegistryFailure)
}
