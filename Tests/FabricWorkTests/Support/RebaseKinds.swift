import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// A shared-document edit shaped like DC's `sync.sharedDocumentEdit` (DC 13.2): `fetchLatest` (remote read),
/// `merge` (local, `.freezesRequest`: base plus patch becomes the bytes to PUT) and `put` (remote), whose
/// resumption is `.rebaseFrom(.fetchLatest)`, so bytes merged against an old base are never resent
/// (attack R1-IC-07).
struct DocumentKind: IntentKind {
    /// `test.document`.
    static let id = IntentKindID("test.document")
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The first step.
    static let initialStep = DocumentStep.fetchLatest
    /// A `put` the server answers with "needs the user" (interactive auth) parks.
    static let userParking = UserParking.mayPark
    /// Independent.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: FakeServer
    /// Storage failures thrown by the transactions recording a `put` response.
    let putRecordFaults: StoreFaults

    /// A document kind on `server` whose `put` recordings throw `putRecordFaults` first.
    init(server: FakeServer, putRecordFaults: StoreFaults = StoreFaults()) {
        self.server = server
        self.putRecordFaults = putRecordFaults
    }

    /// Read, merge, write.
    func placement(of step: DocumentStep) -> StepPlacement {
        switch step {
        case .fetchLatest: .remote(.idempotent, .response)
        case .merge: .local(.freezesRequest)
        case .put: .remote(.requiresVerification, .response)
        }
    }

    /// Independent.
    func lane(for payload: DocumentPayload) -> Lane {
        .independent
    }

    /// `merge`: a patch already in the latest copy succeeds without a PUT; otherwise freeze base plus patch.
    func runLocal(_ step: DocumentStep, _ payload: DocumentPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<DocumentStep, DocumentPayload>
    {
        guard case .merge = step, case .fetched(let base) = payload.base else {
            return .failed(.localFault)
        }
        if base.split(separator: ",").contains(Substring(payload.patch)) {
            return .succeeded
        }
        return .next(.put, payload.with(base: payload.base, frozen: base + "," + payload.patch))
    }

    /// `GET` or `PUT` of the document.
    func runRemote(_ step: DocumentStep, _ payload: DocumentPayload, trace: TraceID) async throws(RemoteFailure)
        -> String
    {
        switch step {
        case .fetchLatest:
            return try await server.fetchDocument()
        case .put:
            guard let frozen = payload.frozen else {
                throw .classified(.localFault)
            }
            return try await server.putDocument(frozen)
        case .merge:
            throw .classified(.localFault)
        }
    }

    /// `fetchLatest` stores the base and moves to `merge`; `put` succeeds unless a fault is due.
    func record(_ step: DocumentStep, _ response: String, _ payload: DocumentPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<DocumentStep, DocumentPayload>
    {
        switch step {
        case .fetchLatest:
            return .next(.merge, payload.with(base: .fetched(response), frozen: nil))
        case .put:
            try putRecordFaults.raiseNext()
            return .succeeded
        case .merge:
            return .failed(.localFault)
        }
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: DocumentStep) -> RejectionMeaning {
        .failure
    }

    /// The read-back after an unknown `put` outcome is the rebase itself, never a resend of old bytes.
    func verify(_ step: DocumentStep, _ payload: DocumentPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .absent
    }

    /// Not observed.
    func isObserved(_ step: DocumentStep, _ payload: DocumentPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// `put` rebases from `fetchLatest`.
    func resumption(of step: DocumentStep) -> Resumption<DocumentStep> {
        switch step {
        case .put: .rebaseFrom(.fetchLatest)
        case .fetchLatest, .merge: .resendCommittedBytes
        }
    }
}

/// The steps of `DocumentKind`.
enum DocumentStep: String, IntentStep {
    /// Read the latest copy.
    case fetchLatest
    /// Merge the patch and freeze the bytes.
    case merge
    /// Write them.
    case put
}

/// The payload of `DocumentKind`.
struct DocumentPayload: IntentPayload {
    /// The entry to add.
    let patch: String
    /// The latest copy, once fetched.
    let base: DocumentBase
    /// The frozen bytes to PUT; absent until `merge` (a decoded key's absence is certain).
    let frozen: String?

    /// A new edit adding `patch`.
    init(patch: String) {
        self.init(patch: patch, base: .notFetched, frozen: nil)
    }

    /// A payload from its parts.
    private init(patch: String, base: DocumentBase, frozen: String?) {
        self.patch = patch
        self.base = base
        self.frozen = frozen
    }

    /// The payload with another base and frozen bytes.
    func with(base: DocumentBase, frozen: String?) -> DocumentPayload {
        DocumentPayload(patch: patch, base: base, frozen: frozen)
    }

    /// Decodes `{patch, base?, frozen?}`.
    init(json: JSONView) throws(JSONDecodingError) {
        patch = try json.decode(String.self, at: "patch")
        base = try json.decodeIfPresent(String.self, at: "base").map(DocumentBase.fetched) ?? .notFetched
        frozen = try json.decodeIfPresent(String.self, at: "frozen")
    }

    /// Encodes `{patch, base?, frozen?}`.
    func jsonValue() -> JSONValue {
        let fetched: String? =
            switch base {
            case .notFetched: nil
            case .fetched(let text): text
            }
        let members = [
            JSONObject.Member(key: "patch", value: .string(patch)),
            fetched.map { JSONObject.Member(key: "base", value: .string($0)) },
            frozen.map { JSONObject.Member(key: "frozen", value: .string($0)) },
        ]
        return .object(JSONObject(members: members.compactMap { $0 }))
    }
}

/// Whether the latest copy was fetched.
enum DocumentBase: Sendable, Equatable {
    /// Not yet.
    case notFetched
    /// The latest copy's text.
    case fetched(String)
}

/// A write guarded by a check step, shaped like EI 1.28's secret-storage writes: `check` (remote read of the
/// current value) and `write` (remote), whose resumption is `.rebaseFrom(.check)`, so a lost response is never
/// resent without re-running the check (attack R2-INTEGRITY-10).
struct CheckedWriteKind: IntentKind {
    /// `test.checkedWrite`.
    static let id = IntentKindID("test.checkedWrite")
    /// Must succeed.
    static let profile = RetryProfile.userVisible
    /// The first step.
    static let initialStep = CheckedStep.check
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Independent.
    static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: FakeServer

    /// Two remote steps.
    func placement(of step: CheckedStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent.
    func lane(for payload: CheckedPayload) -> Lane {
        .independent
    }

    /// No local steps.
    func runLocal(_ step: CheckedStep, _ payload: CheckedPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<CheckedStep, CheckedPayload>
    {
        .failed(.localFault)
    }

    /// Read or write the value.
    func runRemote(_ step: CheckedStep, _ payload: CheckedPayload, trace: TraceID) async throws(RemoteFailure)
        -> String
    {
        switch step {
        case .check: try await server.check()
        case .write: try await server.write(payload.newValue)
        }
    }

    /// `check` moves on only when the precondition holds; `write` succeeds.
    func record(_ step: CheckedStep, _ response: String, _ payload: CheckedPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<CheckedStep, CheckedPayload>
    {
        switch step {
        case .check:
            guard response == payload.expected else {
                return (try? ErrorCode("M_CONFLICT")).map { .failed(.rejected($0)) } ?? .failed(.localFault)
            }
            return .next(.write, payload)
        case .write:
            return .succeeded
        }
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: CheckedStep) -> RejectionMeaning {
        .failure
    }

    /// Never read back: the check step is the read.
    func verify(_ step: CheckedStep, _ payload: CheckedPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .absent
    }

    /// Not observed.
    func isObserved(_ step: CheckedStep, _ payload: CheckedPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// `write` rebases from `check`.
    func resumption(of step: CheckedStep) -> Resumption<CheckedStep> {
        switch step {
        case .write: .rebaseFrom(.check)
        case .check: .resendCommittedBytes
        }
    }
}

/// The steps of `CheckedWriteKind`.
enum CheckedStep: String, IntentStep {
    /// Read the current value.
    case check
    /// Write the new value.
    case write
}

/// The payload of `CheckedWriteKind`.
struct CheckedPayload: IntentPayload {
    /// The value the write expects to replace.
    let expected: String
    /// The value to write.
    let newValue: String

    /// A compare-and-set from `expected` to `newValue`.
    init(expected: String, newValue: String) {
        self.expected = expected
        self.newValue = newValue
    }

    /// Decodes `{expected, newValue}`.
    init(json: JSONView) throws(JSONDecodingError) {
        expected = try json.decode(String.self, at: "expected")
        newValue = try json.decode(String.self, at: "newValue")
    }

    /// Encodes `{expected, newValue}`.
    func jsonValue() -> JSONValue {
        ["expected": .string(expected), "newValue": .string(newValue)]
    }
}
