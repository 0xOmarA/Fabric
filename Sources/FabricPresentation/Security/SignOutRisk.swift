internal import FabricCore
internal import FabricE2EE
package import FabricStore
internal import os

/// What signing this Mac out of an account loses (EI 1.11's logout confirmation, C66): the message keys that no backup
/// this Mac trusts and uploads to holds, whether such a backup exists, and whether a recovery key can unlock it after
/// the sign-out. The sign-out wipes the account's store with every Megolm session in it, so the confirmation says this
/// before the user agrees. A backup the account turned off (`m.key_backup` `enabled: false`) receives nothing, so it
/// counts as none.
///
/// ```swift
/// let risk = await SignOutRisk.read(from: surface.readers)   // nil: the store could not be read
/// ```
nonisolated package struct SignOutRisk: Sendable, Equatable {
    /// The stored inbound sessions no trusted backup holds: with a current version this Mac trusts and uploads to,
    /// those whose `backed_up_gen` is NULL or below its generation; with none, every stored session.
    package let keysAtRisk: Int64
    /// Whether the server holds a backup version this Mac trusts and the account has not turned key backup off.
    package let trustedBackup: Bool
    /// Whether the account's secret storage has a default key, so a recovery key can unlock the backup after the
    /// sign-out (no default key: verdict `noSecretStorage`).
    package let recoverySetUp: Bool

    /// A risk from its parts.
    package init(keysAtRisk: Int64, trustedBackup: Bool, recoverySetUp: Bool = true) {
        self.keysAtRisk = keysAtRisk
        self.trustedBackup = trustedBackup
        self.recoverySetUp = recoverySetUp
    }

    /// The risk of the account whose store `snapshot` reads.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SignOutRisk {
        let state = try BackupStateStore.current(in: snapshot)
        let contents = try SecretStorageReading.contents(in: snapshot)
        let recovery: Bool =
            if case .key(let id) = contents.defaultKey, case .described = contents.descriptions[id] { true } else { false }
        guard state.known != nil, state.trust.allowsUpload, try SecretStorageReading.backupPreference(in: snapshot) != .disabled else {
            return SignOutRisk(keysAtRisk: try BackupEligibility.stored(in: snapshot), trustedBackup: false, recoverySetUp: recovery)
        }
        return SignOutRisk(
            keysAtRisk: try BackupEligibility.count(generation: state.generation, in: snapshot), trustedBackup: true, recoverySetUp: recovery)
    }

    /// The risk of the account whose store `readers` reach; nil when it cannot be read.
    package static func read(from readers: ReaderPool) async -> SignOutRisk? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try read(in: snapshot) }.value
        } catch {
            Log.backup.error("the keys a sign-out would lose could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
