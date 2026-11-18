internal import FabricCore
internal import FabricStore

/// Whether the account already publishes an identity, as this store holds it, when Create Identity
/// (`bootstrapCrossSigning`) is about to upload one, or when the server asks it for a password before taking the upload
/// (EI 1.28: the bootstrap is only for an account with no master key; only the reset replaces one). A press of Create
/// Identity and the silent set-up's retry can race: the one that publishes first stores its keys here, and the other then
/// finds them and ends instead of replacing them, which every other device and person would see as a changed identity.
enum ExistingIdentity: Sendable, Equatable {
    /// No master key is stored: Create Identity goes on.
    case none
    /// The stored master key is one this device holds the private key of: the identity is this device's already.
    case heldHere
    /// A master key this device does not hold is published (another device made it, or it is not readable).
    case elsewhere
    /// The account's own device list is being read again; what it publishes is not known yet.
    case reading

    /// What `device`'s store says now.
    static func of(_ device: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ExistingIdentity {
        guard case .interned(let nid) = try txn.lookup(device.user) else {
            return .none
        }
        let held: [UInt8]? =
            switch try PrivateKeyStore.key(.master, in: txn) {
            case .found(let key): key.publicKey
            case .confirmedAbsent: nil
            }
        if case .found(let master) = try CrossSigningKeys.key(.master, of: nid, in: txn) {
            return held == master.publicKey ? .heldHere : .elsewhere
        }
        if held != nil {
            // This device made an identity the store has not read back from the server yet.
            return .heldHere
        }
        if case .found(let tracked) = try TrackedUserStore.user(nid, in: txn), tracked.consecutiveFailures == 0,
            tracked.listState == .dirty || tracked.listState == .neverQueried
        {
            return .reading
        }
        return .none
    }

    /// How Create Identity ends over this identity: done when this device holds it, the other identity standing when it
    /// does not; none when there is none to end over.
    var end: IdentityOperationEnd? {
        switch self {
        case .heldHere: .succeeded
        case .elsewhere: .concurrentReset
        case .none, .reading: nil
        }
    }
}
