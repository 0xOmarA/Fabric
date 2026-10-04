package import FabricStore

// Persisted codes of the device-list tables of EI 1.5 (`tracked_user`, `device`, `cross_signing_key`), with the
// values the DDL comments list. Codes are append-only: a reader that meets a code it does not know reports
// `corruptRow`, never a default.

/// `tracked_user.tracking`: whether Fabric follows a user's device list (EI 1.14).
package enum Tracking: Int64, PersistedCode, CaseIterable, Sendable {
    /// The user shares an encrypted (or not yet known) room with this account; the list is kept current.
    case tracked = 1
    /// The server said the user left every shared encrypted room; rows stay for attribution.
    case untracked = 2
}

/// `tracked_user.list_state`: the stored form of `DeviceListState` without its payload.
package enum DeviceListStateCode: Int64, PersistedCode, CaseIterable, Sendable {
    /// Not queried since the user became tracked.
    case neverQueried = 1
    /// Matches the server as of `fresh_seq`.
    case fresh = 2
    /// Changed (or continuity was lost) after the last applied query.
    case dirty = 3
    /// The last queries failed; `failures` counts them.
    case failing = 4
}

/// `device.listing`: whether the server still lists a device.
package enum DeviceListing: Int64, PersistedCode, CaseIterable, Sendable {
    /// The last applied query listed it.
    case listed = 1
    /// A later query no longer listed it; kept so old messages stay attributable.
    case deleted = 2
}

/// `device.conflict`: whether the server ever presented other keys for a known device ID (C64).
package enum KeyConflict: Int64, PersistedCode, CaseIterable, Sendable {
    /// The device's keys never changed.
    case none = 1
    /// The server listed the device with different keys; the first keys are kept and the device is never a
    /// recipient (the spec allows no key change for a device ID).
    case serverChangedKeys = 2
}

/// `cross_signing_key.usage`: which of a user's cross-signing keys a row holds (EI 1.14, 1.23).
package enum CrossSigningRole: Int64, PersistedCode, CaseIterable, Sendable {
    /// The master key.
    case master = 1
    /// The self-signing key, signed by the master key.
    case selfSigning = 2
    /// The user-signing key, signed by the master key.
    case userSigning = 3
}

/// `cross_signing_key.validity`: whether a key's required signature checked out when it was stored.
package enum KeyValidity: Int64, PersistedCode, CaseIterable, Sendable {
    /// Signed as required (the master key needs no signature by another key).
    case valid = 1
    /// The required signature is missing or does not verify: the identity reads as none, with a warning.
    case invalid = 2
}
