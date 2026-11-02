internal import FabricCore
internal import FabricStore
internal import FabricWork

/// The remote steps of `e2ee.identityOperation`: exactly one request each, built from the committed payload
/// alone (backbone 4.3).
///
/// Before the request, a crash point due from the step that just committed is reached; after a `put`, the
/// current journal step's crash point is reached, so a crash with the write landed and its response lost is
/// exercised (EI 4.3). A crash point that asks to fail is the process losing ownership: nothing is recorded
/// and the next owner resumes.
struct OperationRemoteSteps {
    /// The kind's context.
    let context: IdentityOperationContext

    /// Issues `step`'s request.
    func run(_ step: IdentityOperationStep, _ payload: IdentityOperationPayload, trace: TraceID) async throws(RemoteFailure)
        -> IdentityOperationResponse
    {
        if let point = payload.pendingCrash.point, case .fail = point.reach() {
            throw .classified(.ownershipLost)
        }
        let requests = OperationRequests(device: context.device, sender: context.sender)
        switch (step, payload.stage) {
        case (.publish, .publishing):
            guard let identity = payload.facts.identity else {
                throw .classified(.localFault)
            }
            switch try await requests.publish(identity.upload, authentication: payload.authentication, trace: trace) {
            case .published: return .published
            case .challenged(let challenge): return .challenged(challenge)
            }
        case (.query, .reading), (.query, .signing):
            return .keys(try await requests.ownKeys(trace: trace))
        case (.fetch, .reading(let progress)):
            guard case .main(let step) = OperationFlow.phase(of: payload), case .check(let kind) = step.phase else {
                throw .classified(.localFault)
            }
            let reads = OperationChecks.reads(of: kind)
            guard reads.indices.contains(progress.results.count), case .document(let document) = reads[progress.results.count] else {
                throw .classified(.localFault)
            }
            return .document(try await context.editing.fetchLatest(document, trace: trace))
        case (.fetch, .patching(let progress)), (.verify, .patching(let progress)):
            guard let patch = progress.current else {
                throw .classified(.localFault)
            }
            return .document(try await context.editing.fetchLatest(patch.document, trace: trace))
        case (.put, .patching(let progress)):
            guard let patch = progress.current, case .frozen(let write) = progress.document else {
                throw .classified(.localFault)
            }
            try await context.editing.put(write, to: patch.document, trace: trace)
            if let point = Self.writePoint(of: payload), case .fail = point.reach() {
                throw .classified(.ownershipLost)
            }
            return .written
        case (.sign, .signing(let signature)):
            return .signature(try await requests.uploadSignature(signature.body, trace: trace))
        case (.backupRead, .reading), (.backupRead, .backup):
            return .version(try await requests.currentVersion(trace: trace))
        case (.backupWrite, .backup(.creating(let authData))):
            return .created(try await requests.createVersion(authData, trace: trace))
        case (.backupWrite, .backup(.signingWrite(let version, _))):
            try await requests.updateVersion(version, authData: version.authData, trace: trace)
            return .versionUpdated
        case (.backupWrite, .backup(.deleting(let version))):
            try await requests.deleteVersion(version, trace: trace)
            return .deleted
        default:
            throw .classified(.localFault)
        }
    }

    /// The crash point of a write in the current journal step or compensation step.
    private static func writePoint(of payload: IdentityOperationPayload) -> CrashPoint? {
        switch OperationFlow.phase(of: payload) {
        case .main(let step): CrashPoint("e2ee.afterIdentityStep", index: Int(step.number))
        case .compensation(let step): CrashPoint("e2ee.afterCompensationStep", index: Int(step.number))
        case .beyond: nil
        }
    }
}
