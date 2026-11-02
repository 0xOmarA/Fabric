internal import Foundation

/// Names for what the harness keeps across runs in `HarnessEnvironment.cacheDirectory` (ES 1.13.1).
///
/// A cached item is valid only for the exact inputs that made it, so its folder or file name carries a digest of them:
/// a changed input (a new tuwunel binary, another base configuration, another macOS) names a new item, and an old one
/// is never read again. Each item is written once and never changed after it is published, so readers need no lock.
enum MachineCache {
    /// The 16 hexadecimal digits of the 64-bit FNV-1a hash of `parts`, each followed by a zero byte so that no two lists
    /// of parts hash the same text.
    ///
    /// The digest only tells inputs apart that the harness itself wrote, never input an adversary chose, so a short
    /// non-cryptographic hash is enough, and the harness links no hashing framework.
    static func digest(of parts: [String]) -> String {
        let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3
        var hash = offsetBasis
        for part in parts {
            for byte in Array(part.utf8) + [0] {
                hash = (hash ^ UInt64(byte)) &* prime
            }
        }
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 &- digits.count)) + digits
    }

    /// The identity of the file at `file`: its device, inode, size and modification time, which change whenever the
    /// file is replaced or rewritten, so a cache keyed by it follows the binary it was built with.
    ///
    /// A symbolic link counts as the file it leads to. A missing file is reported as the missing tool `name`, the
    /// failure a start of that tool would report.
    static func identity(of file: URL, name: String) throws(HarnessFailure) -> String {
        let path = file.resolvingSymlinksInPath().path(percentEncoded: false)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            /* FileManager throws Cocoa errors; whatever the reason, the tool cannot be used. */
            throw .toolMissing(name: name, path: file.path(percentEncoded: false))
        }
        let fields: [Any?] = [
            attributes[.systemNumber], attributes[.systemFileNumber], attributes[.size],
            (attributes[.modificationDate] as? Date)?.timeIntervalSince1970,
        ]
        return fields.map { $0.map { "\($0)" } ?? "-" }.joined(separator: ":")
    }
}
