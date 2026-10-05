package import FabricCore
internal import os

/// The pending-logout item's three calls (EI 1.6, 1.11): the logout journal writes it in `savingServerLogout`,
/// reads it in `serverLogout` and deletes it once the server answered. Every process holds the maintainer, so the
/// app and the agent can both run those steps; like every Keychain call they run on the item's own thread
/// behind the background deadline (K2) and never collapse "unavailable" into "absent".
///
/// ```swift
/// try await custodian.maintainer.savePendingLogout(record, for: account)
/// switch await custodian.maintainer.readPendingLogout(for: account) {
/// case .present(let record): try await end(record.session)
/// case .absent, .malformed: complete()
/// case .unavailable, .cancelled: waitForKeychain()
/// }
/// ```
extension SealingKeyMaintainer {
    /// Writes `record` as the account's pending-logout item, replacing an item an interrupted run of the same
    /// step wrote: add first, and update only when the add found an existing item, as one job on the item's
    /// thread.
    package func savePendingLogout(_ record: PendingLogoutRecord, for account: AccountKey) async throws(LogoutItemFailure) {
        let item = custodian.namespace.pendingLogoutItem(account)
        let value = PendingLogoutItemCodec.encode(record)
        let wait = await custodian.perform(on: item, account: account, deadline: .background) { backend in
            let added = backend.add(item, value: value)
            switch added.outcome {
            case .duplicateItem: return backend.update(item, value: value)
            case .success, .itemNotFound, .unavailable: return added
            }
        }
        try Self.settle(wait, of: .write)
    }

    /// Reads the account's pending-logout item.
    package func readPendingLogout(for account: AccountKey) async -> PendingLogoutRead {
        let item = custodian.namespace.pendingLogoutItem(account)
        let wait = await custodian.perform(on: item, account: account, deadline: .background) { backend in
            backend.read(item)
        }
        switch wait {
        case .answered(.found(let value)):
            switch PendingLogoutItemCodec.decode(value) {
            case .decoded(let record): return .present(record)
            case .malformed: return .malformed
            }
        case .answered(.failed(let status)):
            switch status.outcome {
            case .itemNotFound: return .absent
            case .unavailable(let reason): return .unavailable(reason)
            case .success, .duplicateItem: return .unavailable(.transient(code: status.code))
            }
        case .deadlinePassed:
            return .unavailable(.interactionRequired)
        case .cancelled:
            return .cancelled
        }
    }

    /// Deletes the account's pending-logout item; an item already gone counts as deleted, so a killed step
    /// repeats safely. Only the logout journal calls it, with the consent rebuilt from its persisted stage.
    package func deletePendingLogout(for account: AccountKey, consent: DestructiveConsent) async throws(LogoutItemFailure) {
        guard consent.subject == .account(account) else {
            throw .consentForAnotherSubject
        }
        let item = custodian.namespace.pendingLogoutItem(account)
        let wait = await custodian.perform(on: item, account: account, deadline: .background) { backend in
            backend.delete(item)
        }
        try Self.settle(wait, of: .deletion)
    }

    /// The failure of a write or deletion's answer, if any; a deletion that found no item succeeded.
    private static func settle(_ wait: CallWait<KeychainStatus>, of call: ItemCall) throws(LogoutItemFailure) {
        switch wait {
        case .answered(let status):
            switch (status.outcome, call) {
            case (.success, _), (.itemNotFound, .deletion):
                return
            case (.unavailable(let reason), _):
                Log.identity.notice("pending-logout item call unavailable: status \(status, privacy: .public)")
                throw .unavailable(reason)
            case (.itemNotFound, .write), (.duplicateItem, _):
                throw .unavailable(.transient(code: status.code))
            }
        case .deadlinePassed:
            throw .unavailable(.interactionRequired)
        case .cancelled:
            throw .cancelled
        }
    }
}

/// Which pending-logout call answered: for a deletion, "no item" is success.
private enum ItemCall {
    /// The add-or-replace of `savePendingLogout`.
    case write
    /// The deletion of `deletePendingLogout`.
    case deletion
}

/// What reading the pending-logout item found.
package enum PendingLogoutRead: Sendable, Equatable {
    /// The item holds this record.
    case present(PendingLogoutRecord)
    /// The keychain answered that no item exists.
    case absent
    /// The item exists but is not a record of a layout this build knows; it is never sent anywhere.
    case malformed
    /// The keychain could not answer now.
    case unavailable(Unavailability)
    /// The calling task was cancelled before the keychain answered.
    case cancelled
}

/// Why a pending-logout item call did not happen; every case leaves the item as it was.
package enum LogoutItemFailure: Error, Sendable, Equatable {
    /// The keychain could not answer now (locked, dialog pending past the deadline, denied, transient status;
    /// `-25244` in the agent, which leaves the step to the app, EI 1.11).
    case unavailable(Unavailability)
    /// The consent passed to a deletion names something other than this account.
    case consentForAnotherSubject
    /// The calling task was cancelled before the keychain answered.
    case cancelled
}
