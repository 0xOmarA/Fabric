internal import Foundation

/// The system's answer to `HostIdentitySource`: `gethostuuid()` and `sysctlbyname("kern.bootsessionuuid")`
/// (EI H1, backbone F20).
///
/// This is the unsafe island of backbone 1.6 for the folder: both calls take raw buffers. Nothing else here
/// touches memory directly; the results leave the file as validated 16-byte values.
///
/// ```swift
/// let session = try HostIdentity().bootSession()
/// ```
///
/// Safety: `gethostuuid` writes the 16 bytes of a local `uuid_t`, and `sysctlbyname` is told the size of its local
/// buffer and writes no more than that.
package struct HostIdentity: HostIdentitySource {
    /// The system source.
    package init() {}

    /// `gethostuuid()` with no wait: the value is the IOPlatformUUID and stays the same across runs (H1).
    package func hostUUID() throws(HostIdentityError) -> HostUUID {
        var uuid: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var wait = timespec(tv_sec: 0, tv_nsec: 0)
        guard unsafe gethostuuid(&uuid, &wait) == 0 else {
            throw .hostUUIDUnavailable(errno: errno)
        }
        return try HostUUID(bytes: Self.bytes(of: uuid))
    }

    /// `kern.bootsessionuuid`, a UUID string that changes at every boot (F20).
    package func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        var buffer = [CChar](repeating: 0, count: Self.bootSessionCapacity)
        var size = buffer.count
        guard unsafe sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            throw .bootSessionUnavailable(errno: errno)
        }
        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard let uuid = UUID(uuidString: text) else {
            throw .malformedBootSession
        }
        return try BootSessionUUID(bytes: Self.bytes(of: uuid.uuid))
    }

    /// Room for a 36-character UUID string, its terminator and slack.
    private static let bootSessionCapacity = 64

    /// The 16 bytes of a `uuid_t`, read element by element so no pointer is needed.
    private static func bytes(of uuid: uuid_t) -> [UInt8] {
        [
            uuid.0, uuid.1, uuid.2, uuid.3, uuid.4, uuid.5, uuid.6, uuid.7,
            uuid.8, uuid.9, uuid.10, uuid.11, uuid.12, uuid.13, uuid.14, uuid.15,
        ]
    }
}
