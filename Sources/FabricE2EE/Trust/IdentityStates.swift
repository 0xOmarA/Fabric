package import FabricCore
package import FabricCrypto

/// This account's own cross-signing state (backbone 5.5, EI 1.23), computed at read time by `TrustGraph`.
///
/// The prompt and its options appear together from loaded data, never trickling in (element-x-android#5521):
/// the state stays `loading` until the first own `/keys/query` is applied and DC reports the secret-storage
/// account data loaded. An own identity change switches the state at the next read, without a restart
/// (element-x-ios#3717), because the pin comparison runs on every read.
///
/// ```swift
/// switch try TrustReader(device: own).ownIdentity(secretStorage: .loaded(.configured), in: snapshot) {
/// case .thisDeviceUnverified(let options): showVerifyPrompt(options)
/// default: break
/// }
/// ```
package enum OwnIdentityState: Sendable, Equatable {
    /// Own `/keys/query` or secret-storage account data not loaded yet: no prompt is shown.
    case loading
    /// No master key is published: cross-signing is bootstrapped silently (EI 1.28).
    case noIdentity
    /// The identity exists and this device is not signed by it; the options are computed together.
    case thisDeviceUnverified(VerificationOptions)
    /// This device is signed by a self-signing key that a trusted master key signed.
    case verified
    /// The published master key differs from the pinned one (reset elsewhere or attack).
    case identityChanged(IdentityChange)
}

/// What an unverified device can do to become verified, computed from loaded data in one read.
package struct VerificationOptions: Sendable, Equatable {
    /// Other own devices cross-signed by the published self-signing key, which this device can verify with, in ID order.
    package let verifiers: [DeviceId]
    /// Whether recovery (secret storage with a default key) is set up.
    package let recovery: RecoverySetup

    /// Options from their parts.
    package init(verifiers: [DeviceId], recovery: RecoverySetup) {
        self.verifiers = verifiers
        self.recovery = recovery
    }
}

/// Whether the account has secret storage with a default key, as DC's account data says.
package enum RecoverySetup: Sendable, Equatable {
    /// A default secret-storage key is described.
    case configured
    /// No default key: recovery is not set up.
    case notConfigured
}

/// What DC reports about the secret-storage account data (`m.secret_storage.default_key` and the key
/// descriptions), the second input of `OwnIdentityState.loading`.
package enum SecretStorageState: Sendable, Equatable {
    /// The account data is not loaded yet (before the first sync batch committed it).
    case notLoaded
    /// Loaded; recovery is or is not set up.
    case loaded(RecoverySetup)
}

/// A changed master key: the pinned one and the one the server now publishes.
package struct IdentityChange: Sendable, Equatable {
    /// The key that was pinned (and possibly verified) before.
    package let previous: Ed25519PublicKey
    /// The key published now.
    package let current: Ed25519PublicKey
    /// Whether the previous key was verified, which makes the change a stronger warning.
    package let previousStanding: PreviousIdentityStanding

    /// A change from its parts.
    package init(previous: Ed25519PublicKey, current: Ed25519PublicKey, previousStanding: PreviousIdentityStanding) {
        self.previous = previous
        self.current = current
        self.previousStanding = previousStanding
    }
}

/// How the identity that changed had been trusted.
package enum PreviousIdentityStanding: Sendable, Equatable {
    /// Pinned on first sight only.
    case pinned
    /// Verified by this account.
    case verified
}

/// Another user's identity as pinned on first sight (verification report mode 7, EI 1.23).
package enum UserIdentityState: Sendable, Equatable {
    /// The user publishes no valid master key.
    case noIdentity
    /// Pinned on first sight, not verified.
    case pinned
    /// Verified by this account (our user-signing key signed their master key, read back).
    case verified
    /// The pinned identity changed and the change is not acknowledged.
    case changedUnacknowledged
    /// A verified identity changed.
    case verifiedThenChanged
}

/// How far one device of a user can be trusted, computed at read time (EI 1.23).
package enum DeviceTrust: Sendable, Equatable {
    /// Cross-signed by its owner, whose identity this account verified (or this account's own trusted identity).
    case verified
    /// Cross-signed by its owner, whose identity is pinned but not verified.
    case crossSignedUnverifiedUser
    /// Its owner publishes no identity (a legacy client).
    case identitylessDevice
    /// Its owner publishes an identity that did not sign it.
    case notCrossSigned
    /// Its owner's identity changed since it was pinned or verified.
    case ownerIdentityChanged
    /// The server listed new keys for its ID; the new keys were refused (C64).
    case keysConflict
    /// The server no longer lists it; kept for attribution.
    case deleted
    /// The store holds no such device.
    case unknown
}
