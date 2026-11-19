package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
package import Foundation

/// `sync.stagedMedia` (DC 12.5, 16; ES 1.5.7 MEDIA-10): keeps a sent file's staged ciphertext available to the
/// media repository until it imported the bytes (`OutgoingMediaRecords.markImported`) or 10,000 commits passed,
/// whichever comes first, so the sender's own image is never downloaded again.
///
/// One intent per uploaded file, keyed `staged:<mxc>`, created by the send's `record` step with the file's
/// staged name and encryption in its sealed payload (the only place the key outlives the send). Its one local
/// step waits as an observation until the window ends; `StagedMediaSweep` deletes the files no live send or
/// hold refers to anymore.
///
/// ```swift
/// try kinds.register(StagedMediaKind(staging: paths.staging))
/// ```
package struct StagedMediaKind: IntentKind {
    /// `sync.stagedMedia`.
    package static let id = IntentKindID("sync.stagedMedia")
    /// Housekeeping.
    package static let profile = RetryProfile.maintenance
    /// The only step.
    package static let initialStep = StagedMediaStep.hold
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// Independent of every lane.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// Version 2 records how the file went up (`mode`), so a plain reference imports only a file that went up in clear
    /// (C-13); version 1 payloads read with no mode, which imports only through an encrypted reference whose ciphertext
    /// hash matches.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// How many commits a sent file's ciphertext stays staged at most.
    package static let window: Int64 = 10_000

    /// `accounts/<key>/staging/`.
    private let staging: URL

    /// A kind over the account's staging folder.
    package init(staging: URL) {
        self.staging = staging
    }

    /// Creates the holds of a sent message's uploaded files inside the `record` transaction.
    static func hold(_ uploads: MediaUploads, transaction: TransactionId, creator: IntentCreator, in txn: inout WriteTransaction) throws(StoreFailure) {
        let commit = try PendingCommit.read(in: txn)
        let (expiry, overflow) = commit.value.addingReportingOverflow(window)
        let expires: CommitSeq
        do {
            expires = try CommitSeq(overflow ? .max : expiry)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "staged media window out of range"))
        }
        for upload in uploads.uploadedFiles {
            let payload = StagedMediaPayload(uri: upload.uri, staged: upload.staged, mode: uploads.mode, expires: expires)
            _ = try creator.insert(
                NewIntent<StagedMediaKind>(
                    id: IntentID.random(), payload: payload, key: key(of: upload.uri), source: .internalWork, dependencies: [],
                    trace: TraceID.random()),
                in: &txn)
        }
    }

    /// The idempotency key of a file's hold.
    static func key(of uri: MxcUri) -> IdempotencyKey {
        IdempotencyKey(kind: id, naturalText: "staged:" + uri.rawValue)
    }

    /// Local.
    package func placement(of step: StagedMediaStep) -> StepPlacement {
        .local(.ordinary)
    }

    /// Independent.
    package func lane(for payload: StagedMediaPayload) -> Lane {
        .independent
    }

    /// Ends at once when the window passed; otherwise waits for it as an observation.
    package func runLocal(_ step: StagedMediaStep, _ payload: StagedMediaPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<StagedMediaStep, StagedMediaPayload>
    {
        guard try PendingCommit.read(in: txn) < payload.expires else {
            return .succeeded
        }
        return .awaitObservation(.hold, payload)
    }

    /// No remote step.
    package func runRemote(_ step: StagedMediaStep, _ payload: StagedMediaPayload, trace: TraceID) async throws(RemoteFailure) -> StagedMediaReleased {
        throw .classified(.localFault)
    }

    /// No remote step.
    package func record(
        _ step: StagedMediaStep, _ response: StagedMediaReleased, _ payload: StagedMediaPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<StagedMediaStep, StagedMediaPayload> {
        .failed(.localFault)
    }

    /// Never asked.
    package func interpret(_ rejection: ErrorCode, at step: StagedMediaStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked.
    package func verify(_ step: StagedMediaStep, _ payload: StagedMediaPayload, trace: TraceID) async -> VerificationOutcome<StagedMediaReleased> {
        .absent
    }

    /// The window ended: the commit counter passed the expiry, or the repository imported the file (its staged
    /// copy is gone).
    package func isObserved(_ step: StagedMediaStep, _ payload: StagedMediaPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        if snapshot.version.commitSeq >= payload.expires {
            return .observed
        }
        let path = payload.staged.url(in: staging).path(percentEncoded: false)
        return FileManager.default.fileExists(atPath: path) ? .notYet : .observed
    }

    /// No remote step to resume.
    package func resumption(of step: StagedMediaStep) -> Resumption<StagedMediaStep> {
        .resendCommittedBytes
    }

    /// Outgoing changes anywhere re-check the window: sends happen as commits pass.
    package func watchedChanges(for step: StagedMediaStep, _ payload: StagedMediaPayload) -> ObservationWatch {
        .changes([WatchedChange(kind: .outgoing, scope: .account)])
    }
}

/// The steps of `sync.stagedMedia`.
package enum StagedMediaStep: String, IntentStep {
    /// Waits for the window to end.
    case hold
}

/// The response type of a kind without remote steps.
package struct StagedMediaReleased: Sendable, Equatable {
    /// No response exists.
    package init() {}
}

/// One uploaded file's hold: where it went, its staged ciphertext, how it went up, and the commit its window ends at.
///
/// JSON form `{"uri", "staged", "mode", "expires"}`; `mode` is absent in version 1 payloads and read as nil.
package struct StagedMediaPayload: IntentPayload {
    /// The URI the file was uploaded to.
    package let uri: MxcUri
    /// The staged ciphertext.
    package let staged: StagedUpload
    /// How the file went up: its ciphertext (an encrypted room) or its plaintext; nil for a version 1 hold.
    package let mode: UploadMode?
    /// The commit the window ends at.
    package let expires: CommitSeq

    /// A payload from its parts.
    package init(uri: MxcUri, staged: StagedUpload, mode: UploadMode?, expires: CommitSeq) {
        self.uri = uri
        self.staged = staged
        self.mode = mode
        self.expires = expires
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        uri = try json.decode(MxcUri.self, at: "uri")
        staged = try json.decode(StagedUpload.self, at: "staged")
        if let view = json["mode"] {
            mode = try UploadMode(json: view)
        } else {
            mode = nil
        }
        expires = try SendCommits.decode(json, at: "expires")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        guard let mode else {
            return ["uri": uri.jsonValue(), "staged": staged.jsonValue(), "expires": SendCommits.json(expires)]
        }
        return ["uri": uri.jsonValue(), "staged": staged.jsonValue(), "mode": mode.jsonValue(), "expires": SendCommits.json(expires)]
    }
}

/// One uploaded file of a sent message.
struct UploadedFile: Sendable, Equatable {
    /// Where it went.
    let uri: MxcUri
    /// Its staged ciphertext.
    let staged: StagedUpload
}

extension MediaUploads {
    /// The files that reached the server, thumbnail first.
    var uploadedFiles: [UploadedFile] {
        var files: [UploadedFile] = []
        if case .file(let thumbnail) = thumbnail, case .uploaded(let uri) = thumbnail.state {
            files.append(UploadedFile(uri: uri, staged: thumbnail.staged))
        }
        if case .uploaded(let uri) = file.state {
            files.append(UploadedFile(uri: uri, staged: file.staged))
        }
        return files
    }
}
