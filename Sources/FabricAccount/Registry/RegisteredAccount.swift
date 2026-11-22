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
    /// What the account may do on its server (EI 1.36); orthogonal to the stage.
    package let access: AccountAccess
    /// The guest this row replaces, if any (EI 1.8).
    package let replaces: RowReplacement
    /// How the account signed in on this Mac (DESIGN 3.24.2).
    package let signIn: SignInMethod

    /// Whether this sign-in belongs in the account list, including when the same device needs reauthentication.
    package var isSignedIn: Bool {
        switch stage {
        case .active, .softLoggedOut: true
        case .creating, .retired, .loggingOut, .unknown: false
        }
    }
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
    /// The account's access, written with the row (EI 1.36).
    package let access: AccountAccess
    /// The guest the row replaces (EI 1.8).
    package let replaces: RowReplacement
    /// How the account signed in (DESIGN 3.24.2).
    package let signIn: SignInMethod

    /// A full account's registration that replaces no guest and records no sign-in method: a store provisioned outside a
    /// sign-in.
    package init(key: AccountKey, userId: UserId, deviceId: DeviceId, homeserver: HomeserverURL) {
        self.init(key: key, userId: userId, deviceId: deviceId, homeserver: homeserver, access: .member, replaces: .original, signIn: .notRecorded)
    }

    /// A registration from all its parts.
    package init(
        key: AccountKey, userId: UserId, deviceId: DeviceId, homeserver: HomeserverURL, access: AccountAccess, replaces: RowReplacement,
        signIn: SignInMethod
    ) {
        self.key = key
        self.userId = userId
        self.deviceId = deviceId
        self.homeserver = homeserver
        self.access = access
        self.replaces = replaces
        self.signIn = signIn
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

/// The result of the joint compare-and-set that finishes a row replacing a guest (EI 1.8).
package enum ReplacementOutcome: Sendable, Equatable {
    /// The row is `active`; what became of the guest it replaces.
    case applied(RegisteredAccount, guest: ReplacedGuestOutcome)
    /// The row is not `creating(creatingStore)` at the expected sequence any more; its current state, nothing written.
    case lostRace(current: RegisteredAccount)
}

/// What the joint compare-and-set did with the replaced guest's row.
package enum ReplacedGuestOutcome: Sendable, Equatable {
    /// It was a guest that was `active` or `softLoggedOut`: now `retired(.replacedAtUpgrade)`.
    case retired
    /// It was not ownable, no longer a guest, or gone: left as it was (EI 1.36 residual risks).
    case leftAsItWas

    /// The case name, for logs.
    var name: String {
        switch self {
        case .retired: "retired"
        case .leftAsItWas: "was left as it was"
        }
    }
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
    /// The account's access cannot make this change: only `guest → member` exists (EI 1.8, 1.36).
    case accessUnchanged(AccountAccess)
    /// The account is registered already; a new device login always has a new key.
    case alreadyRegistered(AccountKey)
    /// Only the app creates rows.
    case creationForbidden(RegistryWriter)
    /// Only the app changes an account's access or finishes a replacement (EI 1.8).
    case appOnlyChange(RegistryWriter)
    /// The row is in a stage whose row may not be removed by this writer (only an interrupted creation, by the
    /// app, or a finished server logout).
    case removalForbidden(StageChange)
}

/// One `account` row decoded.
struct AccountRow: SQLRowDecodable, Sendable {
    /// The decoded row.
    let account: RegisteredAccount

    /// Decodes `account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces,
    /// sign_in`. Malformed identifiers and URLs are `corruptRow`; an unknown stage or access is `unknown` and an unknown
    /// sign-in method `notRecorded`, never corruption.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawKey = try row.text(0)
        let rawUser = try row.text(1)
        let rawDevice = try row.text(2)
        let rawHomeserver = try row.text(3)
        let stage = StoredStage(code: try row.int64(4), detail: try row.optionalBlob(5)).stage
        let rawSequence = try row.int64(6)
        let ordinal = try row.int64(7)
        let access = AccountAccess(code: try row.int64(8))
        let rawReplaces = try row.optionalText(9)
        let signIn = SignInMethod(code: try row.int64(10))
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
        let replaces: RowReplacement
        switch rawReplaces {
        case .none:
            replaces = .original
        case .some(let text):
            guard let guest = try? AccountKey(text) else {
                throw row.failure(9, .outOfRange)
            }
            replaces = .replacing(guest)
        }
        account = RegisteredAccount(
            key: key, userId: userId, deviceId: deviceId, homeserver: homeserver, stage: stage, sequence: sequence,
            ordinal: ordinal, access: access, replaces: replaces, signIn: signIn)
    }
}

/// A lock the server put on an account (`M_USER_LOCKED`), as the registry stores it (CR-W12-72).
package struct AccountLock: Sendable, Hashable {
    /// The error's `error` text, when the server gave one.
    package let reason: UserText?

    /// A lock with the server's `reason`.
    package init(reason: UserText?) {
        self.reason = reason
    }
}

/// Whether the registry holds a lock for an account.
package enum StoredLock: Sendable, Hashable {
    /// The server locked it and nothing has proven the lock lifted since.
    case locked(AccountLock)
    /// No lock is stored.
    case unlocked
}
