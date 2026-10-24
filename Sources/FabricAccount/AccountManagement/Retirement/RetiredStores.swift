package import FabricAPI
package import FabricCore
package import FabricStore

/// The retired stores of a user that a new device can still use (EI 1.11, 1.12): the stores whose inbound Megolm
/// sessions the new store salvages (`e2ee.salvageRetired`, imported with provenance `imported` so history stays
/// readable and reaches the backup), and the old devices offered for removal (`retiredSessionsOffered`).
///
/// A retired store stays in place, byte-identical, until the user removes it through the logout journal; this
/// type only reads the registry and the file system. A store is a salvage source when its directory still holds
/// a store and its retirement left the key readable: a lost sealing key (`sealingKeyLost`) or a missing store
/// (`storeMissing`) has nothing to salvage. Every retired device of the user other than the new one is offered
/// for removal, since the server may still list it (a revoked device usually is gone already; deleting a device
/// that is gone answers 404, which the deletion treats as done).
///
/// ```swift
/// let retired = try await RetiredStores.of(user: session.userId, on: session.homeserver, in: registry, paths: paths)
/// let offer = RetiredSessionsDriver(offering: retired.devices(except: session.deviceId))
/// ```
package struct RetiredStores: Sendable, Equatable {
    /// The user's retired accounts on the homeserver, in registry order.
    package let accounts: [RetiredAccount]

    /// The retired stores `accounts` (none when the registry could not be read).
    package init(accounts: [RetiredAccount]) {
        self.accounts = accounts
    }

    /// The retired accounts of `user` on `homeserver`.
    package static func of(
        user: UserId, on homeserver: HomeserverURL, in registry: AccountRegistry, paths: FabricPaths
    ) async throws(RegistryFailure) -> RetiredStores {
        let rows = try await registry.accounts()
        let retired = rows.compactMap { row -> RetiredAccount? in
            guard row.userId == user, row.homeserver == homeserver, case .retired(let reason) = row.stage else {
                return nil
            }
            let presence: RetiredStorePresence =
                switch FilePresence.of(StoreLocation(root: paths, account: row.key).paths.store) {
                case .present: .present
                case .absent: .absent
                case .unknown(let failure): .unknown(failure)
                }
            return RetiredAccount(row: row, reason: reason, store: presence)
        }
        return RetiredStores(accounts: retired)
    }

    /// The stores whose inbound sessions a new store of the user salvages: every one whose file was not found absent
    /// (a store that could not be looked for now stays a source, and the salvage reads it again, EI 1.11), the guest a
    /// full account on this Mac replaced (`replacedAtUpgrade`, EI 1.36) included.
    package var salvageSources: [RetiredAccount] {
        accounts.filter { account in
            switch account.store {
            case .present, .unknown: break
            case .absent: return false
            }
            switch account.reason {
            case .copiedFromAnotherMac, .rolledBack, .deviceRevoked, .storeIdentityConflict, .replacedAtUpgrade: return true
            case .sealingKeyLost, .storeMissing: return false
            }
        }
    }

    /// The retired guest stores of the user whose held values a new store carries over (`sync.carryHeld`, DC 9.10): every
    /// retired row whose access is `guest`, whatever its retirement reason, whose file was not found absent.
    package var heldValueSources: [RetiredAccount] {
        accounts.filter { account in
            switch (account.row.access, account.store) {
            case (.guest, .present), (.guest, .unknown): true
            case (.guest, .absent), (.member, _), (.unknown, _): false
            }
        }
    }

    /// The retired devices to offer for removal, without `current`.
    package func devices(except current: DeviceId) -> [DeviceId] {
        accounts.map(\.row.deviceId).filter { $0 != current }
    }
}

/// One retired account of the user.
package struct RetiredAccount: Sendable, Equatable {
    /// Its registry row.
    package let row: RegisteredAccount
    /// Why it was retired.
    package let reason: RetirementReason
    /// Whether its store is still on disk.
    package let store: RetiredStorePresence
}

/// Whether a retired account's store file exists (`FilePresence`: only `ENOENT` is absence).
package enum RetiredStorePresence: Sendable, Equatable {
    /// `store.sqlite` exists.
    case present
    /// Looking for it answered `ENOENT`.
    case absent
    /// Looking for it failed otherwise.
    case unknown(StoreFailure)
}
