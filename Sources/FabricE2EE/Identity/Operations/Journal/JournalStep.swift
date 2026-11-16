internal import FabricStore

/// A step number of an operation's journal (EI 1.28's table numbers, 1 to 99): what `identity_operation.step`
/// records while the operation runs and what the crash point `e2ee.afterIdentityStep(k)` is indexed by.
package struct JournalStepNumber: Sendable, Hashable, Comparable {
    /// The number.
    package let number: Int64

    /// The first step of every operation.
    static let first = JournalStepNumber(validated: 1)
    /// The step that confirms a generated identity published and makes its private keys this device's (EI 1.28
    /// step 3): until it commits, the keys an upload may already have published are held only in the material
    /// (EI 1.26 `publicKeysNotPublished`).
    static let confirmation = JournalStepNumber(validated: 3)
    /// The largest step number.
    static let maximum: Int64 = 99

    /// A number from 1 to 99.
    init(_ number: Int64) throws(JournalCodeError) {
        guard (1...Self.maximum).contains(number) else {
            throw .outOfRange(number)
        }
        self.number = number
    }

    /// Wraps a number known to be in range.
    private init(validated number: Int64) {
        self.number = number
    }

    /// Orders by number.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.number < rhs.number }
}

/// What `identity_operation.step` stores: a running step, a compensation step (`compensating(k)`, EI 1.28) or
/// how the operation ended.
///
/// Codes: a running step is its number (1 to 99); compensation step k is 100 + k; an end is 1000 + the end's
/// code. A code in none of these ranges is a corrupt row, never a default.
package enum JournalStepCode: Sendable, Hashable {
    /// Running at this journal step.
    case running(JournalStepNumber)
    /// Running this compensation step (1 based).
    case compensating(Int64)
    /// Ended this way; the material is gone.
    case ended(IdentityOperationEnd)

    /// The stored code.
    var rawValue: Int64 {
        switch self {
        case .running(let step): step.number
        case .compensating(let step): 100 + step
        case .ended(let end): 1000 + end.rawValue
        }
    }

    /// Decodes a stored code.
    init(stored code: Int64) throws(StoreFailure) {
        switch code {
        case 1...JournalStepNumber.maximum:
            guard let step = try? JournalStepNumber(code) else {
                throw Self.corrupt
            }
            self = .running(step)
        case 101...199:
            self = .compensating(code - 100)
        case 1001...1999:
            guard let end = IdentityOperationEnd(rawValue: code - 1000) else {
                throw Self.corrupt
            }
            self = .ended(end)
        default:
            throw Self.corrupt
        }
    }

    /// The failure of a code outside every range.
    private static var corrupt: StoreFailure {
        .corruptRow(RowLocation(module: .e2ee, column: "identity_operation.step", defect: .outOfRange))
    }
}

/// How an identity operation ended (EI 1.28), shown by the settings sheet until the user dismisses it.
package enum IdentityOperationEnd: Int64, Sendable, Hashable, CaseIterable {
    /// Every step completed.
    case succeeded = 1
    /// Another device published its identity after ours (found at step 5, or at steps 8 and 10 followed by
    /// compensation): its identity stands and this device is offered verification.
    case concurrentReset = 2
    /// The published master key after our upload is not the one we generated (EI 1.28 step 3).
    case resetSuperseded = 3
    /// Another client kept writing a stale default key over ours (EI 1.28 step 10, five rounds).
    case concurrentEditing = 4
    /// `setupRecovery` found a default key set up meanwhile on another device; the user can enter that key.
    case recoveryCreatedElsewhere = 5
    /// `changeRecoveryKey` found the default key changed elsewhere; its own entries were removed.
    case concurrentRecoveryKeyChange = 6
    /// The operation writes secret storage, which is never written without the cross-signing secrets.
    case crossSigningKeysNotHeld = 7
    /// The secrets the entered key opens do not derive the published keys (or there are none to open).
    case secretsDoNotMatchIdentity = 8
    /// A concurrent backup version won and its key is not in secret storage under the entered key.
    case backupKeyUnavailable = 9
    /// The account publishes no cross-signing identity, which the operation needs.
    case noIdentity = 10
    /// The backup version to replace changed while `resetBackup` ran.
    case backupVersionChanged = 11
    /// This device's signature by the self-signing key never appeared in `/keys/query` (three read-backs), the server
    /// refused it although it holds this device's keys, or no upload is left to publish those keys (EI 1.12).
    case deviceSignatureNotVisible = 12
    /// `resetBackup` found keys in the version it would replace that this device does not hold (the restore could not
    /// bring them in: their sender is unknown, their copy is unusable, their room is not in the store, or another
    /// device uploaded them after the restore), or more keys than the user consented to lose: nothing was created,
    /// written or deleted, and replacing the backup needs the user's consent naming the server's count of keys, which
    /// the journal row keeps (`IdentityOperations.consentRequest(of:in:)`; EI 1.27, C73).
    case consentRequired = 13
    /// `resetBackup` found backup turned off (`m.key_backup` `enabled: false`): before it restored or created anything, or
    /// while it waited for this Mac's keys to reach the version it created, which it then deleted, so nothing uploads to a
    /// new version that holds part of the keys. The old version is the current one, it was not deleted, and the key in
    /// `m.megolm_backup.v1` was not replaced (EI 1.27).
    case backupDisabled = 14
    /// The identity upload was accepted, but every read of EI 1.28 step 3 showed the earlier identity or none (B-6): the
    /// generated private keys are kept in the private-key store, so nothing generated is lost, and the own device list
    /// is read again.
    case publicationUnconfirmed = 15
}

/// Why a journal code was refused.
enum JournalCodeError: Error, Sendable, Equatable {
    /// A step number outside 1 to 99.
    case outOfRange(Int64)
}
