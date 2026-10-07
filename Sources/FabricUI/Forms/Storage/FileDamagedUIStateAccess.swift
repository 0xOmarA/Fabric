package import FabricCore
internal import FabricSQLite
package import Foundation

/// The production access to the kept damaged UI files (ES 1.8.14): they sit beside `ui.sqlite` in the data root and
/// are named `ui.sqlite.corrupt-<n>`.
///
/// Reading opens the file on a read-only connection and runs one `SELECT` over the `draft` table, row by row, so a
/// page that is damaged stops the pass at that row and everything before it is kept (`readToTheEnd` says whether the
/// end was reached). Nothing here writes, renames or deletes a kept file, except `remove`, which needs a consent for
/// exactly this subject and touches only files of this name inside the data root.
///
/// ```swift
/// let access = FileDamagedUIStateAccess(root: paths.root)
/// let files = try await access.damagedFiles()
/// ```
nonisolated package struct FileDamagedUIStateAccess: DamagedUIStateAccess {
    /// The data root the files sit in.
    private let root: URL

    /// Access to the kept files under `root`.
    package init(root: URL) {
        self.root = root
    }

    /// The kept files of the data root, in name order; their `-wal` and `-shm` companions are not listed.
    @concurrent package func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile] {
        let manager = FileManager.default
        let names: [String]
        do {
            names = try manager.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        } catch {
            throw .cannotList
        }
        return names.filter(Self.isKeptFile).sorted().map { name in
            let url = root.appending(path: name, directoryHint: .notDirectory)
            let size = (try? manager.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? NSNumber)?.int64Value ?? 0
            return DamagedUIFile(url: url, name: name, byteCount: size)
        }
    }

    /// Reads every draft row the damaged file still gives.
    @concurrent package func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage {
        let connection: SQLiteConnection
        let statement: SQLiteStatement
        do {
            connection = try SQLiteConnection(path: file.url.path(percentEncoded: false), mode: .readOnly)
        } catch {
            throw .cannotRead
        }
        defer { connection.close() }
        do {
            statement = try connection.prepared("SELECT account, room_id, thread, document FROM draft")
        } catch {
            throw error.code == .corrupt || error.code == .notADatabase ? .notADatabase : .cannotRead
        }
        var drafts: [SalvagedDraft] = []
        var skipped = 0
        while true {
            do {
                guard case .row = try statement.step() else {
                    return DraftSalvage(drafts: drafts, skippedRows: skipped, readToTheEnd: true)
                }
            } catch {
                return DraftSalvage(drafts: drafts, skippedRows: skipped, readToTheEnd: false)
            }
            if let draft = Self.draft(of: statement) {
                drafts.append(draft)
            } else {
                skipped += 1
            }
        }
    }

    /// Removes the file and its companions.
    @concurrent package func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure) {
        guard consent.subject == .damagedInterfaceState, Self.isKeptFile(file.name),
            file.url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL
        else {
            throw .cannotRemove
        }
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let url = file.url.deletingLastPathComponent().appending(path: file.name + suffix, directoryHint: .notDirectory)
            guard manager.fileExists(atPath: url.path(percentEncoded: false)) else {
                continue
            }
            do {
                try manager.removeItem(at: url)
            } catch {
                throw .cannotRemove
            }
        }
    }

    /// Whether `name` is a kept damaged UI database (not one of its companions).
    private static func isKeptFile(_ name: String) -> Bool {
        name.hasPrefix("ui.sqlite.corrupt-") && !name.hasSuffix("-wal") && !name.hasSuffix("-shm")
    }

    /// The account of a stored key: the 32 hex digits as text bytes, or the 16 raw bytes they stand for.
    private static func account(of stored: [UInt8]) -> AccountKey? {
        switch stored.count {
        case 32: try? AccountKey(String(decoding: stored, as: UTF8.self))
        case 16: try? AccountKey(stored.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())
        default: nil
        }
    }

    /// The draft of the current row, or `nil` when the row is not one Fabric understands.
    private static func draft(of statement: SQLiteStatement) -> SalvagedDraft? {
        guard case .blob(let accountBytes) = statement.column(at: 0), case .text(let room) = statement.column(at: 1),
            case .text(let thread) = statement.column(at: 2), case .blob(let document) = statement.column(at: 3),
            let account = Self.account(of: accountBytes)
        else {
            return nil
        }
        if thread == "main" {
            return SalvagedDraft(account: account, room: room, thread: .main, sealedDocument: document)
        }
        guard thread.hasPrefix("thread:") else {
            return nil
        }
        return SalvagedDraft(account: account, room: room, thread: .thread(rootEvent: String(thread.dropFirst("thread:".count))), sealedDocument: document)
    }
}
