package import FabricCore
package import FabricStore
internal import FabricWork
package import Foundation

/// DC's implementation of FabricMedia's `OutgoingMediaReader` (DC 12.5, 16; ES 1.5.7 MEDIA-10): the staged
/// ciphertext of a file this device uploaded, so the media repository imports it into its cache instead of
/// downloading what was just sent.
///
/// FabricSync cannot import FabricMedia (both sit beside each other in the graph), so the conformance is a
/// forwarding extension in the target that composes them, mapping `StagedUpload` to FabricMedia's
/// `StagedCiphertext` (its `StagedFile` under the staging folder and its `AttachmentEncryption`).
///
/// ```swift
/// let records = OutgoingMediaRecords(readers: readers, staging: paths.staging)
/// if case .known(let staged) = await records.stagedFile(for: uri) { ...import...; await records.markImported(uri) }
/// ```
package struct OutgoingMediaRecords: Sendable {
    /// Store snapshots.
    private let readers: ReaderPool
    /// `accounts/<key>/staging/`.
    private let staging: URL

    /// Records over `readers` and the account's staging folder.
    package init(readers: ReaderPool, staging: URL) {
        self.readers = readers
        self.staging = staging
    }

    /// The staged ciphertext uploaded to `uri` and how it went up: known while its hold lasts and the file exists,
    /// confirmed absent when no send of this device uploaded to `uri` or the file was released, unavailable when the
    /// store cannot answer.
    package func stagedFile(for uri: MxcUri) async -> Knowledge<HeldUpload> {
        let lookup: IntentPayloadLookup<StagedMediaPayload>
        do {
            lookup = try await readers.read { snapshot throws(StoreFailure) -> IntentPayloadLookup<StagedMediaPayload> in
                guard let holder = try snapshot.query(LiveIntentByKeyQuery.holder, StagedMediaKind.key(of: uri).bytes).first,
                    let id = try? IntentID(bytes: holder)
                else {
                    return .noRow
                }
                return try IntentRecords.payload(of: id, as: StagedMediaKind.self, in: snapshot)
            }.value
        } catch {
            return .unavailable(.storeFailed(.transient))
        }
        guard case .found(let hold) = lookup,
            FileManager.default.fileExists(atPath: hold.staged.url(in: staging).path(percentEncoded: false))
        else {
            return .confirmedAbsent
        }
        return .known(HeldUpload(staged: hold.staged, mode: hold.mode))
    }

    /// The media repository holds the bytes of `uri` now: the staged copy is deleted, which ends its hold at the
    /// next outgoing change (the hold's observation sees the file gone).
    package func markImported(_ uri: MxcUri) async {
        guard case .known(let held) = await stagedFile(for: uri) else {
            return
        }
        try? FileManager.default.removeItem(at: held.staged.url(in: staging))
    }
}

/// One file this device uploaded whose staged ciphertext is still held.
package struct HeldUpload: Sendable, Equatable {
    /// The staged ciphertext.
    package let staged: StagedUpload
    /// How it went up; nil for a hold an older build wrote.
    package let mode: UploadMode?
}

/// The live intent holding an idempotency key (`intent_live_key`).
enum LiveIntentByKeyQuery: StoreQuery {
    /// By key.
    case holder

    /// The key bytes.
    typealias Bindings = [UInt8]
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL: failed and cancelled rows never hold a key.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE idempotency_key = ?1 AND state NOT IN (5, 6)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
