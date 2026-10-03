/// Where the custody check and the identity gate learn which Mac and which boot session they run in (EI 1.7,
/// H1, backbone F20).
///
/// The system answer is `HostIdentity`, the one unsafe island file of this folder (backbone 1.6); tests pass a
/// double that names another Mac or another boot session, so copy and boot-change detection are exercised
/// without touching the machine.
///
/// ```swift
/// let host: any HostIdentitySource = HostIdentity()
/// let here = try host.hostUUID()
/// ```
package protocol HostIdentitySource: Sendable {
    /// This Mac's hardware UUID (`gethostuuid()`, equal to the IOPlatformUUID).
    func hostUUID() throws(HostIdentityError) -> HostUUID
    /// The current boot session (`kern.bootsessionuuid`), which changes at every boot.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID
}

/// A Mac's hardware UUID as 16 bytes, stored in `identity_binding.host_uuid` when a store is created, so a store
/// copied to another Mac (Migration Assistant, a disk clone, a sync folder) is recognised before any Olm use
/// (EI 1.7, C13, C101). Not a secret; it names a machine.
package struct HostUUID: Sendable, Hashable {
    /// The UUID's 16 bytes.
    package let bytes: [UInt8]

    /// Validates 16 bytes.
    package init(bytes: [UInt8]) throws(HostIdentityError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }
}

/// One boot session's UUID as 16 bytes (backbone F20). The owner compares it with
/// `identity_binding.boot_session` at every acquisition, and only a change runs the identity gate (EI 1.7).
/// FabricE2EE's `BootSessionID` carries the same bytes inside the store; the composition root converts, because
/// FabricAccount and FabricE2EE share no target.
package struct BootSessionUUID: Sendable, Hashable {
    /// The UUID's 16 bytes.
    package let bytes: [UInt8]

    /// Validates 16 bytes.
    package init(bytes: [UInt8]) throws(HostIdentityError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }
}

/// Why the host identity could not be read.
package enum HostIdentityError: Error, Sendable, Equatable {
    /// `gethostuuid()` failed with this `errno`.
    case hostUUIDUnavailable(errno: Int32)
    /// `sysctlbyname("kern.bootsessionuuid")` failed with this `errno`.
    case bootSessionUnavailable(errno: Int32)
    /// The boot session text was not a UUID.
    case malformedBootSession
    /// An identifier had this many bytes instead of sixteen.
    case wrongLength(Int)
}
