internal import FabricCore
package import FabricStore
internal import FabricWork
package import Foundation

/// The cleanup pass of staged media (DC 12.5, 16): deletes the staged ciphertext no live send or hold refers to
/// anymore, after the transactions that ended them committed (a cancel, a dismissed failure, an expired hold).
///
/// A file staged by ES's preparer whose command is still in the inbox or in memory is referred to by nothing in
/// the store yet, so only files older than `minimumAge` are candidates; the runtime runs the pass at ownership
/// acquisition and after a cancel. `spill/` and its files belong to the readers of DC 6.3 and are never touched.
///
/// ```swift
/// let deleted = try await StagedMediaSweep(readers: readers, staging: paths.staging).sweep(minimumAge: .seconds(3_600), now: Date())
/// ```
package struct StagedMediaSweep: Sendable {
    /// Store snapshots.
    private let readers: ReaderPool
    /// `accounts/<key>/staging/`.
    private let staging: URL

    /// A sweep over `readers` and the account's staging folder.
    package init(readers: ReaderPool, staging: URL) {
        self.readers = readers
        self.staging = staging
    }

    /// Deletes unreferenced staged files whose last change is at least `minimumAge` before `now`; returns their names.
    package func sweep(minimumAge: Duration, now: Date) async throws(StoreFailure) -> [String] {
        let referenced = try await readers.read { snapshot throws(StoreFailure) in try Self.referencedNames(in: snapshot) }.value
        let cutoff = now.addingTimeInterval(-Double(minimumAge.components.seconds))
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: staging, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        var deleted: [String] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard !referenced.contains(name), let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                values.isRegularFile == true, let modified = values.contentModificationDate, modified <= cutoff
            else {
                continue
            }
            if (try? FileManager.default.removeItem(at: entry)) != nil {
                deleted.append(name)
            }
        }
        return deleted.sorted()
    }

    /// The staged names live sends (failed ones included, until the user dismisses them), room photos and holds refer to.
    private static func referencedNames(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<String> {
        var names: Set<String> = []
        for bytes in try snapshot.query(StagingIntentQuery.live, NoBindings()) {
            guard let id = try? IntentID(bytes: bytes) else {
                continue
            }
            if case .found(let send) = try IntentRecords.payload(of: id, as: SendRoomEventKind.self, in: snapshot), case .files(let uploads) = send.media {
                names.insert(uploads.file.staged.name)
                switch uploads.thumbnail {
                case .file(let upload), .skipped(let upload): names.insert(upload.staged.name)
                case .none: break
                }
            }
            if case .found(let hold) = try IntentRecords.payload(of: id, as: StagedMediaKind.self, in: snapshot) {
                names.insert(hold.staged.name)
            }
            if case .found(let photo) = try IntentRecords.payload(of: id, as: SetRoomPhotoKind.self, in: snapshot) {
                names.insert(photo.command.image.name)
            }
        }
        return names
    }
}

/// The intents that may refer to staged files: sends, room photos and holds that are not succeeded or cancelled.
enum StagingIntentQuery: StoreQuery {
    /// Live and failed rows of the three kinds.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "SELECT intent_id FROM intent WHERE kind IN ('sync.sendRoomEvent', 'sync.setRoomPhoto', 'sync.stagedMedia') AND state NOT IN (4, 6)"
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
