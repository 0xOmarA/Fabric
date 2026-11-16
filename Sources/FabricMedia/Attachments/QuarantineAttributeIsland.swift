internal import Foundation

/// The unsafe island of the received-file mark (BB 1.6; hostile-input audit A5): writing the `com.apple.quarantine`
/// extended attribute on a file Fabric wrote.
///
/// Foundation's safe form (`URLResourceValues.quarantineProperties`) goes through Launch Services, which also records a
/// row in the person's quarantine events database (`~/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2`)
/// for every file it marks; every test that saved or opened a file would add rows there. The attribute alone is what
/// Gatekeeper and the opening app check, so the mark writes it directly with `setxattr`, whose path and value are
/// pointers that strict memory safety marks unsafe.
///
/// ```swift
/// guard QuarantineAttributeIsland.write(Array("0081;67a1b2c3;Fabric;".utf8), to: path) else { throw .io }
/// ```
///
/// Safety: the path and the value are Swift values converted for the call alone (a C string and the array's own bytes,
/// with its count), and nothing keeps a pointer after `setxattr` returns.
nonisolated enum QuarantineAttributeIsland {
    /// The attribute's name.
    static let name = "com.apple.quarantine"

    /// Writes `value` as the file's quarantine attribute, replacing any it had, without following a symbolic link;
    /// whether it was written.
    static func write(_ value: [UInt8], to path: String) -> Bool {
        unsafe setxattr(path, name, value, value.count, 0, XATTR_NOFOLLOW) == 0
    }
}
