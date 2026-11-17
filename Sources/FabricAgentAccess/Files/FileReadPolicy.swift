internal import Foundation

/// The refused locations of agent access 7.7, as one table: whatever path a model picks, a file is read from this Mac
/// only when its resolved path (its folders' symbolic links resolved by the bridge, accepted only when it names the
/// opened descriptor's device and inode) is in none of them. No grant option and no step lifts them.
///
/// | Rule | Refused when the resolved path |
/// |------|--------------------------------|
/// | `outsideHome` | is outside the home folder and outside `/Volumes/`, or is on the boot volume's devices and outside the home folder (so `/Volumes/Macintosh HD/...` is judged like the path it names) |
/// | `hidden` | has any component that starts with `.` (`~/.ssh`, `~/.claude`, `.git`, `.env`, `/Volumes/.timemachine`), `..` included, so a path that climbs out of a folder is never judged by the folder it names first |
/// | `library` | is under `~/Library`, has a `Library` component directly below a `Users/<name>` pair, or has a `Backups.backupdb` component |
/// | `fabricData` | is under Fabric's data root |
///
/// Components are compared after Unicode case folding and NFD normalisation, because APFS is case- and
/// normalisation-insensitive by default and the resolved path keeps the case the caller used: `~/library/...`,
/// `~/LIBRARY/...` and a decomposed `Library` all count as under `~/Library`.
///
/// ```swift
/// let policy = FileReadPolicy(home: home, dataRoot: paths.root.path, bootDevices: [stat.device])
/// if case .refused(let rule) = policy.verdict(resolvedPath: stat.resolvedPath, device: stat.device) { throw .fileNotAllowed(rule) }
/// ```
package struct FileReadPolicy: Sendable, Hashable {
    /// The user's home folder's components, folded.
    private let home: [String]
    /// Fabric's data root's components, folded.
    private let dataRoot: [String]
    /// The devices of the boot volume group (its system and data volumes), compared by `st_dev`.
    private let bootDevices: Set<Int64>

    /// A policy for the user whose home folder is `home`, with Fabric's data root at `dataRoot` and the boot volume
    /// group on `bootDevices`.
    package init(home: String, dataRoot: String, bootDevices: Set<Int64>) {
        self.home = Self.components(home)
        self.dataRoot = Self.components(dataRoot)
        self.bootDevices = bootDevices
    }

    /// The verdict for a file whose resolved path is `resolvedPath` on `device`.
    package func verdict(resolvedPath: String, device: Int64) -> FileReadVerdict {
        guard resolvedPath.hasPrefix("/") else {
            return .refused(.outsideHome)
        }
        return verdict(Self.components(resolvedPath), device: device, viaVolume: false)
    }

    /// The verdict over folded components. A `/Volumes/<name>/...` path on the boot volume's devices is judged once
    /// more as the path it names below the volume.
    private func verdict(_ parts: [String], device: Int64, viaVolume: Bool) -> FileReadVerdict {
        if parts.contains(where: { $0.hasPrefix(".") }) {
            return .refused(.hidden)
        }
        if Self.isUnder(parts, dataRoot) {
            return .refused(.fabricData)
        }
        let inHome = Self.isUnder(parts, home)
        if inHome, parts.count > home.count, parts[home.count] == "library" {
            return .refused(.library)
        }
        if parts.contains("backups.backupdb") || Self.hasLibraryBelowUsers(parts) {
            return .refused(.library)
        }
        if inHome {
            return .allowed
        }
        guard parts.count > 2, parts[0] == "volumes", !viaVolume else {
            return .refused(.outsideHome)
        }
        guard bootDevices.contains(device) else {
            return .allowed
        }
        return verdict(Array(parts.dropFirst(2)), device: device, viaVolume: true)
    }

    /// Whether `parts` has a `Library` component directly below a `Users/<name>` pair anywhere.
    private static func hasLibraryBelowUsers(_ parts: [String]) -> Bool {
        guard parts.count >= 3 else {
            return false
        }
        for index in 0..<(parts.count - 2) where parts[index] == "users" && parts[index + 2] == "library" {
            return true
        }
        return false
    }

    /// Whether `parts` is `prefix` or below it.
    private static func isUnder(_ parts: [String], _ prefix: [String]) -> Bool {
        !prefix.isEmpty && parts.count >= prefix.count && Array(parts.prefix(prefix.count)) == prefix
    }

    /// The path's non-empty components, each NFD-normalised and case-folded; `.` components dropped.
    private static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.decomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil).decomposedStringWithCanonicalMapping }
            .filter { $0 != "." }
    }
}

/// What the file read policy decided (agent access 7.7).
package enum FileReadVerdict: Sendable, Hashable {
    /// The path is in no refused location.
    case allowed
    /// The path is in a refused location, named by its rule.
    case refused(FileLocationRule)
}
