internal import FabricCore
internal import FabricSQLite
internal import Foundation
internal import os

/// Detection of damaged files and the `recreate` policy's rename-aside (backbone 2.4, 5.2, 5.4).
///
/// A file of a `salvageReadOnly` kind is never touched: its failure is reported and its bytes stay as they
/// are. A file of a `recreate` kind is renamed to `<name>.corrupt-<n>` together with its `-wal` and `-shm`
/// (so the kept copy still opens with its log) and a new file takes its place; nothing is deleted.
enum CorruptionRecovery {
    /// Whether the file at `url` passes `PRAGMA quick_check`, read on a connection that cannot write it.
    static func inspect(_ url: URL, kind: StoreFileKind, profile: ConnectionProfile) -> FileCondition {
        do {
            let connection = try ConnectionOpener(kind: kind, profile: profile).open(url, as: .inspection, mode: .existingOnly)
            defer { connection.close() }
            guard try StatementRunner.scalar("PRAGMA quick_check(1)", on: connection) == .text("ok") else {
                return .damaged
            }
            return .sound
        } catch .corrupt {
            return .damaged
        } catch {
            return .unreadable(error)
        }
    }

    /// Renames a damaged file and its companions aside and returns the new name of the database file.
    static func renameAside(_ url: URL) throws(StoreFailure) -> URL {
        let manager = FileManager.default
        let aside = firstFreeAsideName(for: url)
        do {
            try manager.moveItem(at: url, to: aside)
            for (companion, asideCompanion) in zip(StoreFiles.companions(of: url), StoreFiles.companions(of: aside))
            where manager.fileExists(atPath: companion.path(percentEncoded: false)) {
                try manager.moveItem(at: companion, to: asideCompanion)
            }
        } catch {
            throw StoreFailure(FileSystemFailure(.rename, error: error))
        }
        Log.store.fault("damaged \(url.lastPathComponent, privacy: .public) renamed aside to \(aside.lastPathComponent, privacy: .public)")
        return aside
    }

    /// `<name>.corrupt-<n>` with the smallest `n` not in use.
    private static func firstFreeAsideName(for url: URL) -> URL {
        let manager = FileManager.default
        let candidates = (1...).lazy.map { URL(filePath: url.path(percentEncoded: false) + ".corrupt-\($0)") }
        return candidates.first { !manager.fileExists(atPath: $0.path(percentEncoded: false)) }
            ?? URL(filePath: url.path(percentEncoded: false) + ".corrupt-\(UUID().uuidString)")
    }
}

/// What an integrity check found.
enum FileCondition {
    /// The file passed.
    case sound
    /// The file is damaged.
    case damaged
    /// The file could not be checked for another reason (busy, I/O).
    case unreadable(StoreFailure)
}
