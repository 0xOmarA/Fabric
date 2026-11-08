internal import FabricAPI
internal import FabricCore
internal import FabricNet
package import FabricStore
package import FabricSync

/// The server's `m.upload.size` as the account's stored server facts hold it (ES 1.2.5, DC 12.5, C91;
/// `authed-content-repo.yaml` "Clients SHOULD use this as a guide when uploading content"): the send's `checkLimits`
/// step reads it from its own transaction, so the limit is the one the owner's last `ServerFactsJob` refresh recorded
/// for this account's server, never a value captured when the runtime started.
///
/// Every account context of every role reads its limit through this source (the W12.1 repair, R031): the app, the
/// agent and `FabricHost` compose the same `AccountContext`, so no role can send a file the server said is too large.
/// A guest never fetches `/media/config` (DC 9.10), and a server that states no size leaves the limit unknown; the
/// server's 413 then decides.
///
/// ```swift
/// if case .bytes(let limit) = try StoredUploadLimit().uploadLimit(in: txn), size > limit { block() }
/// ```
package struct StoredUploadLimit: UploadLimitSource {
    /// The source; it holds nothing, every read goes to the store.
    package init() {}

    /// The stated `m.upload.size` of the facts `txn` holds, or unknown when they were never recorded, the media
    /// configuration is not known, or it states no size.
    package func uploadLimit(in txn: borrowing WriteTransaction) throws(StoreFailure) -> UploadLimit {
        Self.limit(of: try ServerFactsRecord.read(in: txn))
    }

    /// The limit `stored` states.
    package static func limit(of stored: StoredServerFacts) -> UploadLimit {
        guard case .known(let config) = stored.values.mediaConfig, let size = config.uploadSize else {
            return .unknown
        }
        return .bytes(size)
    }
}
