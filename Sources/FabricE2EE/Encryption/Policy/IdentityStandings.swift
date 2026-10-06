internal import FabricCore
internal import FabricStore

/// Reads what the sharing policy needs about recipients from the trust tables (EI 1.14, 1.18, 1.23): whether a
/// user publishes a valid master key, how this account pinned it, and whether each device is cross-signed.
///
/// Read only: `CrossSigningKeys` stores identities as `/keys/query` reports them and the trust graph writes the
/// pins; nothing here changes either.
///
/// ```swift
/// let identity = try IdentityStandings.identity(of: bobNid, in: txn)
/// let verdict = try policy.evaluate(identity: identity) { () throws(StoreFailure) in
///     try IdentityStandings.signing(of: device, owner: bob, in: txn)
/// }
/// ```
enum IdentityStandings {
    /// The cross-signing identity of `user`: a valid stored master key with the pin this account holds for it.
    static func identity(of user: UserNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> UserIdentityStanding {
        guard case .found(let master) = try CrossSigningKeys.key(.master, of: user, in: txn), master.validity == .valid else {
            return .noIdentity
        }
        guard let row = try txn.query(PinQuery.byUser, user).first else {
            return .publishes(.unpinned)
        }
        return .publishes(row.standing)
    }

    /// Whether `device`, owned by `owner`, carries a valid signature by the owner's current self-signing key.
    static func signing(of device: StoredDevice, owner: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> DeviceSigning
    {
        switch try DeviceCrossSigning.verdict(for: device, owner: owner, in: txn) {
        case .crossSigned: .crossSigned
        case .notCrossSigned: .notCrossSigned
        }
    }

    /// The block a send to `users` meets (C69): a verified identity that changed first, then an unacknowledged
    /// change of a pinned one; none when every pin is settled.
    static func block(for users: [UserNamed], in txn: borrowing WriteTransaction) throws(StoreFailure) -> PolicyBlockCheck {
        var verifiedChanged: [UserId] = []
        var unacknowledged: [UserId] = []
        for user in users {
            switch try identity(of: user.nid, in: txn) {
            case .publishes(.verifiedThenChanged): verifiedChanged.append(user.id)
            case .publishes(.changedUnacknowledged): unacknowledged.append(user.id)
            case .publishes(.unpinned), .publishes(.pinned), .publishes(.verified), .noIdentity: break
            }
        }
        if !verifiedChanged.isEmpty {
            return .blocked(.verifiedIdentityChanged(verifiedChanged))
        }
        if !unacknowledged.isEmpty {
            return .blocked(.identityChangeUnacknowledged(unacknowledged))
        }
        return .clear
    }
}

/// A user with its interned integer.
struct UserNamed: Sendable, Hashable {
    /// The user.
    let id: UserId
    /// Its integer.
    let nid: UserNid
}

/// Whether the recipients' pins block a send.
enum PolicyBlockCheck: Sendable, Equatable {
    /// No pin blocks it.
    case clear
    /// This block holds.
    case blocked(PolicyBlock)
}

/// `identity_pin.state` (EI 1.5): 1 pinned, 2 verified, 3 changedUnacknowledged, 4 verifiedThenChanged.
private enum PinStateCode: Int64, PersistedCode, CaseIterable, Sendable {
    /// Pinned on first sight.
    case pinned = 1
    /// Verified.
    case verified = 2
    /// Changed, not acknowledged.
    case changedUnacknowledged = 3
    /// Verified, then changed.
    case verifiedThenChanged = 4
}

/// One pin's state.
private struct PinRow: SQLRowDecodable, Sendable {
    /// The pin as the policy reads it.
    let standing: IdentityPinStanding

    /// Decodes `state`; an unknown code is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        standing =
            switch try row.code(PinStateCode.self, 0) {
            case .pinned: .pinned
            case .verified: .verified
            case .changedUnacknowledged: .changedUnacknowledged
            case .verifiedThenChanged: .verifiedThenChanged
            }
    }
}

/// Reads one user's pin.
private enum PinQuery: StoreQuery {
    /// By user.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// The pin.
    typealias Row = PinRow

    /// The SQL.
    var sql: StaticString { "SELECT state FROM identity_pin WHERE user_nid = ?" }

    /// Runs per recipient of an encrypted send.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
