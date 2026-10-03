package import FabricAPI
package import FabricCore
package import FabricStore

/// One row of the registry's `account` table (EI 1.5).
package struct RegisteredAccount: Sendable, Equatable {
    /// The account's key and directory name.
    package let key: AccountKey
    /// The signed-in user.
    package let userId: UserId
    /// The device of this store.
    package let deviceId: DeviceId
    /// The homeserver's validated base URL.
    package let homeserver: HomeserverURL
    /// The lifecycle stage.
    package let stage: AccountStage
    /// The compare-and-set counter: the expected value of the next transition.
    package let sequence: StageSequence
    /// The display order.
    package let ordinal: Int64
}

/// `account.stage_seq`: +1 per transition; every transition names the value it expects (EI 1.8).
package struct StageSequence: Sendable, Hashable, Comparable {
    /// The counter, never negative.
    package let value: Int64

    /// Validates a stored counter.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
}

/// What the app registers when login starts creating a new device's store.
package struct NewRegistration: Sendable {
    /// The account's key.
    package let key: AccountKey
    /// The user.
    package let userId: UserId
    /// The new device.
    package let deviceId: DeviceId
    /// The homeserver.
    package let homeserver: HomeserverURL

    /// A registration from its parts.
    package init(key: AccountKey, userId: UserId, deviceId: DeviceId, homeserver: HomeserverURL) {
        self.key = key
        self.userId = userId
        self.deviceId = deviceId
        self.homeserver = homeserver
    }
}

/// Whether the registry names an account.
package enum RegistryLookup: Sendable, Equatable {
    /// The account's row.
    case found(RegisteredAccount)
    /// The registry holds no row for the key.
    case confirmedAbsent
}

/// The result of a compare-and-set transition (EI 1.8: a process that loses re-reads and re-decides).
package enum TransitionOutcome: Sendable, Equatable {
    /// The row now holds the new stage.
    case applied(RegisteredAccount)
    /// Another process changed the row first; this is its current state, and nothing was written.
    case lostRace(current: RegisteredAccount)
}

/// The result of removing a row.
package enum RemovalOutcome: Sendable, Equatable {
    /// The row is gone.
    case removed
    /// Another process changed the row first; nothing was deleted.
    case lostRace(current: RegisteredAccount)
}

/// Why a registry operation did not happen.
package enum RegistryFailure: Error, Sendable, Equatable {
    /// The registry database failed, or this build may not write it (`schemaTooNew`).
    case store(StoreFailure)
    /// The change exists, but this writer may not make it (EI 1.8 table).
    case forbidden(StageChange)
    /// No writer may make this change.
    case invalidTransition(StageChange)
    /// The registry has no row for the account.
    case accountNotFound(AccountKey)
    /// The account is registered already; a new device login always has a new key.
    case alreadyRegistered(AccountKey)
    /// Only the app creates rows.
    case creationForbidden(RegistryWriter)
    /// The row is in a stage whose row may not be removed by this writer (only an interrupted creation, by the
    /// app, or a finished server logout).
    case removalForbidden(StageChange)
}

/// One `account` row decoded.
struct AccountRow: SQLRowDecodable, Sendable {
    /// The decoded row.
    let account: RegisteredAccount

    /// Decodes `account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal`. Malformed
    /// identifiers and URLs are `corruptRow`; an unknown stage is `AccountStage.unknown`, never corruption.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawKey = try row.text(0)
        let rawUser = try row.text(1)
        let rawDevice = try row.text(2)
        let rawHomeserver = try row.text(3)
        let stage = StoredStage(code: try row.int64(4), detail: try row.optionalBlob(5)).stage
        let rawSequence = try row.int64(6)
        let ordinal = try row.int64(7)
        guard let key = try? AccountKey(rawKey) else {
            throw row.failure(0, .outOfRange)
        }
        guard let userId = try? UserId(rawUser) else {
            throw row.failure(1, .outOfRange)
        }
        guard let deviceId = try? DeviceId(rawDevice) else {
            throw row.failure(2, .outOfRange)
        }
        guard let homeserver = try? HomeserverURL(validating: rawHomeserver) else {
            throw row.failure(3, .outOfRange)
        }
        guard let sequence = try? StageSequence(rawSequence) else {
            throw row.failure(6, .outOfRange)
        }
        account = RegisteredAccount(
            key: key, userId: userId, deviceId: deviceId, homeserver: homeserver, stage: stage, sequence: sequence,
            ordinal: ordinal)
    }
}
