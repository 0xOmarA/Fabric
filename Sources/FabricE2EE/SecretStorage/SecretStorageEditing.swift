package import FabricCore
package import FabricJSON
package import FabricWork

/// DC's shared-document sub-steps for secret-storage documents (EI 1.25, 5.2 D8; DC 13.2, 13.3), as the
/// identity operations run them inside their own steps under their own `resumption` (EI 1.28).
///
/// The editor (`SharedDocumentEditor`) and the merge rules of the secret-storage patches live in FabricSync,
/// one layer above FabricE2EE, so the contract is declared here at the lowest consuming level (backbone G2)
/// and FabricRuntime supplies the conformance over FabricSync's editor and merge, as it does for
/// `RollbackMarkerEditing`. The rules therefore exist once: a patch changes only its own entries, keeps
/// unknown fields and malformed entries verbatim, and a failed precondition is reported, never parked.
///
/// Each remote call is exactly one request: `fetchLatest` always asks the server (404 is a confirmed absence,
/// never the synced copy, C22) and `put` sends the frozen content once; the calling kind decides where a failed
/// `put` resumes (its check step, attack R2-INTEGRITY-10).
///
/// ```swift
/// let latest = try await editing.fetchLatest(patch.document, trace: trace)
/// switch editing.merge(patch, onto: latest) {
/// case .write(let content): try await editing.put(content, to: patch.document, trace: trace)
/// case .alreadyApplied: next()
/// case .preconditionFailed, .needsAttention: stop()
/// }
/// ```
package protocol SecretStorageEditing: Sendable {
    /// `GET` the document from the server; a 404 is `.absent`.
    func fetchLatest(_ document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) -> DocumentCopy
    /// Applies `patch` to `latest` (DC 13.3): pure, so it runs inside the kind's local step.
    func merge(_ patch: SecretStoragePatch, onto latest: DocumentCopy) -> PatchMerge
    /// `PUT` the frozen content once.
    func put(_ write: DocumentWrite, to document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure)
    /// Whether `latest` shows `patch`'s effect (DC 13.2 `verify`).
    func isApplied(_ patch: SecretStoragePatch, in latest: DocumentCopy) -> Bool
}

/// The latest server copy of one document as `fetchLatest` read it.
///
/// JSON form: `null` for a confirmed absence, otherwise the content object.
package enum DocumentCopy: Sendable, Hashable, JSONCodable {
    /// The server has no such document (404).
    case absent
    /// The document's content, exactly as the server returned it.
    case present(JSONObject)

    /// The content object, empty for an absent document.
    package var object: JSONObject {
        switch self {
        case .absent: JSONObject()
        case .present(let object): object
        }
    }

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

/// The exact content a merge froze for the one `PUT` of a document.
package struct DocumentWrite: Sendable, Hashable, JSONCodable {
    /// The content object, the latest copy's other members included.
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

/// What merging a patch onto the latest copy decided (DC 13.2 `merge`).
package enum PatchMerge: Sendable, Equatable {
    /// Freeze this content and send it once.
    case write(DocumentWrite)
    /// The latest copy already shows the patch: no write (a lost response whose write landed).
    case alreadyApplied
    /// The patch must change an entry the latest copy does not let Fabric decode: the user decides (C22).
    case needsAttention
    /// The patch's precondition does not hold: no write, and the calling kind decides what that means
    /// (`concurrentRecoveryKeyChange`, `recoveryCreatedElsewhere`, or a no-op inverse during compensation).
    case preconditionFailed
}
