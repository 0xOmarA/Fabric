package import FabricCore
package import FabricJSON
package import FabricWork

/// DC's shared-document sub-steps for this device's rollback marker, its entry in the one document every device's
/// marker shares, `app.fabric.rollback_markers` (`RollbackMarkerDocument`; EI 1.7, 5.2 D8; DC 13.2, 13.3), as
/// `e2ee.confirmIdentity` runs them inside its own steps. The copies are the whole document; the merge touches
/// only this device's entry.
///
/// The editor (`SharedDocumentEditor`) and the merge rule of the `advanceMarker` patch (`RollbackMarkerPatch`)
/// live in FabricSync, one layer above FabricE2EE, so the contract is declared here at the lowest consuming
/// level (backbone G2) and FabricRuntime supplies the conformance over FabricSync's editor and merge, the same
/// way it supplies `OutboundCustody`. Keeping the rule in one place means the marker is merged exactly as DC
/// 13.3 writes it: the precondition (latest absent, or the same `store_id` with a watermark not above the new
/// one) is evaluated against the latest server copy, unknown fields are kept, and a failed precondition is
/// reported to the calling kind, never parked.
///
/// Each remote call is exactly one request: `fetchLatest` always asks the server (404 is a confirmed absence,
/// never the synced copy) and `put` sends the frozen content once; the kind decides where a failed `put`
/// resumes (`.rebaseFrom(.fetchLatest)`, attack R2-INTEGRITY-10's audit).
///
/// ```swift
/// let latest = try await marker.fetchLatest(trace: trace)
/// switch marker.merge(MarkerAdvance(store: store, watermark: watermark), onto: latest) {
/// case .write(let content): try await marker.put(content, trace: trace)
/// case .alreadyApplied: confirm()
/// case .preconditionFailed: retire()
/// }
/// ```
package protocol RollbackMarkerEditing: Sendable {
    /// `GET` the document from the server, without the entries of devices the server no longer lists; a 404 is
    /// `.absent`.
    func fetchLatest(trace: TraceID) async throws(RemoteFailure) -> MarkerCopy
    /// Applies `advanceMarker(store, watermark)` to `latest` (DC 13.3): pure, so it runs inside the kind's
    /// local step.
    func merge(_ advance: MarkerAdvance, onto latest: MarkerCopy) -> MarkerMerge
    /// `PUT` the frozen content once.
    func put(_ write: MarkerWrite, trace: TraceID) async throws(RemoteFailure)
    /// Whether `latest` shows `advance` (the read-back of DC 13.2 `verify`).
    func isApplied(_ advance: MarkerAdvance, in latest: MarkerCopy) -> Bool
}

/// The latest server copy of the marker document as `fetchLatest` read it.
///
/// JSON form: `null` for a confirmed absence, otherwise the document's content object.
package enum MarkerCopy: Sendable, Hashable, JSONCodable {
    /// The server has no marker document (404).
    case absent
    /// The marker document's content as the server returned it, less the entries of devices that no longer exist.
    case present(JSONObject)

    /// Decodes `null` or the content object.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = json.isNull ? .absent : .present(try JSONObject(json: json))
    }

    /// Encodes `null` or the content object.
    package func jsonValue() -> JSONValue {
        switch self {
        case .absent: .null
        case .present(let object): .object(object)
        }
    }
}

/// The typed patch `advanceMarker(storeId, watermark)`: this store at its current custody watermark.
package struct MarkerAdvance: Sendable, Hashable {
    /// The store the marker must name.
    package let store: MarkerStoreIdentity
    /// The store's custody watermark when the patch was merged.
    package let watermark: CustodyWatermark

    /// The patch for `store` at `watermark`.
    package init(store: MarkerStoreIdentity, watermark: CustodyWatermark) {
        self.store = store
        self.watermark = watermark
    }
}

/// The exact content a merge froze for the one `PUT` of the marker document.
package struct MarkerWrite: Sendable, Hashable, JSONCodable {
    /// The content object, unknown fields of the latest copy included.
    package let content: JSONObject

    /// The frozen `content`.
    package init(content: JSONObject) {
        self.content = content
    }

    /// Decodes the content object.
    package init(json: JSONView) throws(JSONDecodingError) {
        content = try JSONObject(json: json)
    }

    /// Encodes the content object.
    package func jsonValue() -> JSONValue {
        .object(content)
    }
}

/// What merging `advanceMarker` onto the latest copy decided (DC 13.2 `merge`).
package enum MarkerMerge: Sendable, Equatable {
    /// Freeze this content and send it once.
    case write(MarkerWrite)
    /// The latest copy already names this store at this watermark: no write (a lost response whose write
    /// landed, or a relaunch that finds its own marker).
    case alreadyApplied
    /// The latest copy names another store, a higher watermark, or is no marker at all: no write, and the
    /// calling kind retires the store (EI 1.7).
    case preconditionFailed
}
