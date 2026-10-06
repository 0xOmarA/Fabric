package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.uploadSignatures` (EI 1.24 step 1, 1.34; C68): uploads a verification's cross-signing signatures on
/// the automatic lane `.serial(.signatureUploads)`, which never sits behind a parked prompt, and confirms them
/// by read-back before the flow may report success (E6).
///
/// Steps: `sign` (local) builds the signed objects from the stored keys the flow fixed and commits them, so
/// every attempt sends the same bytes; `upload` posts them (idempotent: a dropped response is retried with the
/// same bytes); `confirm` reads `/keys/query` and requires every signature. A read-back that misses them sends
/// the upload again, at most three times, then fails the flow with `signatureNotVisible`; a refusal (the
/// response's `failures` or a definitive rejection) fails it with `signatureRejected`. The read-back is a step
/// of its own (as in DC's shared-document kinds, CR-W4-1), so the flow learns of a refusal in a recording
/// transaction.
///
/// ```swift
/// try kinds.register(UploadSignaturesKind(device: own, sender: coordinator, flows: service))
/// ```
package struct UploadSignaturesKind: IntentKind {
    /// `e2ee.uploadSignatures`.
    package static let id = IntentKindID("e2ee.uploadSignatures")
    /// A verification must end typed; the upload must eventually go through or be refused.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = UploadSignaturesStep.sign
    /// It never waits for the user (lint L13: it runs on an automatic lane).
    package static let userParking = UserParking.never
    /// The signature lane only.
    package static let permittedLanes: Set<LaneKind> = [.signatureUploads]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// Read-backs that may miss before the flow fails.
    static let missLimit = 3

    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The flows the outcome is reported to.
    private let flows: VerificationService

    /// A kind for `device` sending through `sender`, reporting to `flows` (whose creator holds the kinds its
    /// effects use: `SendToDeviceKind`, `QueryKeysKind`, `ClaimKeysKind`).
    package init(device: OwnDevice, sender: any RequestSender, flows: VerificationService) {
        self.device = device
        self.sender = sender
        self.flows = flows
    }

    /// `sign` is local; the requests are remote and idempotent, confirmed by their responses (the read-back is
    /// the `confirm` step).
    package func placement(of step: UploadSignaturesStep) -> StepPlacement {
        switch step {
        case .sign: .local(.ordinary)
        case .upload, .confirm: .remote(.idempotent, .response)
        }
    }

    /// The signature lane.
    package func lane(for payload: UploadSignaturesPayload) -> Lane {
        .serial(.signatureUploads)
    }

    /// Builds and commits the signed upload.
    package func runLocal(_ step: UploadSignaturesStep, _ payload: UploadSignaturesPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<UploadSignaturesStep, UploadSignaturesPayload>
    {
        guard case .sign = step else {
            return .failed(.localFault)
        }
        guard case .found(let flow) = try VerificationFlowStore.flow(payload.flow, own: device, in: txn) else {
            return .failed(.localFault)
        }
        switch try SignatureBuilder.build(payload.targets, flow: flow.identity, own: device, in: txn) {
        case .success(let upload):
            return .next(.upload, UploadSignaturesPayload(flow: payload.flow, targets: payload.targets, stage: .signed(upload), misses: payload.misses))
        case .failure(let failure):
            Log.verification.notice("signatures could not be built: \(String(describing: failure), privacy: .public)")
            try flows.report(.signaturesFailed(.signatureRejected(nil)), to: payload.flow, in: &txn)
            return .failed(.localFault)
        }
    }

    /// Issues the upload or the read-back.
    package func runRemote(_ step: UploadSignaturesStep, _ payload: UploadSignaturesPayload, trace: TraceID) async throws(RemoteFailure)
        -> SignatureResponse
    {
        guard case .signed(let upload) = payload.stage else {
            throw .classified(.localFault)
        }
        let options = SendOptions(priority: .userInitiated, trace: trace)
        switch step {
        case .sign:
            throw .classified(.localFault)
        case .upload:
            guard let content = try? JSONMap<JSONMap<JSONObject>>(json: try JSONDocument.parse(upload.body.encoded()).root) else {
                throw .classified(.localFault)
            }
            do {
                let received = try await sender.send(UploadCrossSigningSignatures(content: content), scope: device.scope, options: options)
                guard let failures = received.value.failures, !failures.entries.isEmpty else {
                    return .uploaded
                }
                return .refused(Self.firstCode(in: failures))
            } catch {
                if case .rejected(let kind, _) = error {
                    return .refused(kind.specCode.flatMap { try? ErrorCode($0) })
                }
                throw RemoteFailure(e2ee: error)
            }
        case .confirm:
            let users = Array(Set(upload.expected.map(\.user))).sorted { $0.rawValue < $1.rawValue }
            do {
                let received = try await sender.send(DeviceKeysQuery(users: users), scope: device.scope, options: options)
                return upload.expected.allSatisfy { Self.visible($0, in: received.value) } ? .visible : .missing
            } catch {
                throw RemoteFailure(e2ee: error)
            }
        }
    }

    /// Records the answer: an upload goes on to its read-back; a visible read-back confirms the flow's
    /// signatures; a miss uploads again (bounded); a refusal fails the flow.
    package func record(
        _ step: UploadSignaturesStep, _ response: SignatureResponse, _ payload: UploadSignaturesPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UploadSignaturesStep, UploadSignaturesPayload> {
        switch response {
        case .uploaded:
            return .next(.confirm, payload)
        case .refused(let code):
            Log.verification.notice("signature upload refused by the server")
            try flows.report(.signaturesFailed(.signatureRejected(code)), to: payload.flow, in: &txn)
            return code.map { .failed(.rejected($0)) } ?? .failed(.gaveUp)
        case .visible:
            Log.verification.info("signature upload confirmed by read-back: \(payload.targets.count, privacy: .public)")
            try flows.report(.signaturesConfirmed(payload.targets), to: payload.flow, in: &txn)
            return .succeeded
        case .missing:
            let misses = payload.misses + 1
            guard misses < Self.missLimit else {
                Log.verification.notice("uploaded signatures never appeared in /keys/query")
                try flows.report(.signaturesFailed(.signatureNotVisible), to: payload.flow, in: &txn)
                return .failed(.gaveUp)
            }
            return .next(.upload, UploadSignaturesPayload(flow: payload.flow, targets: payload.targets, stage: payload.stage, misses: misses))
        }
    }

    /// A definitive rejection the request path did not turn into `refused` (none expected) fails the intent.
    package func interpret(_ rejection: ErrorCode, at step: UploadSignaturesStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the steps are confirmed by their responses.
    package func verify(_ step: UploadSignaturesStep, _ payload: UploadSignaturesPayload, trace: TraceID) async
        -> VerificationOutcome<SignatureResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: UploadSignaturesStep, _ payload: UploadSignaturesPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The committed bytes are sent again as they are.
    package func resumption(of step: UploadSignaturesStep) -> Resumption<UploadSignaturesStep> {
        .resendCommittedBytes
    }

    /// The first error code of a `failures` map.
    private static func firstCode(in failures: JSONMap<JSONMap<JSONObject>>) -> ErrorCode? {
        let keys = failures.entries.keys.sorted { $0.rawValue < $1.rawValue }
        for user in keys {
            guard let byKey = failures.entries[user] else {
                continue
            }
            for key in byKey.entries.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                if case .some(.string(let text)) = byKey.entries[key]?["errcode"], let code = try? ErrorCode(text) {
                    return code
                }
            }
        }
        return nil
    }

    /// Whether `expected` appears in a `/keys/query` answer.
    private static func visible(_ expected: ExpectedSignature, in result: DeviceKeysQueryResult) -> Bool {
        guard let signer = try? KeyID(parsing: expected.signer) else {
            return false
        }
        let signatures: Signatures? =
            switch expected.target {
            case .peerDevice, .ownDevice:
                (try? DeviceId(expected.keyName)).flatMap { result.devices[expected.user]?[$0]?.validValue?.signatures }
            case .peerMaster:
                result.masterKeys[expected.user]?.validValue?.signatures
            }
        return signatures?.signers.contains { signerEntry in signerEntry.signatures[signer] != nil } ?? false
    }
}

/// What a remote step of `e2ee.uploadSignatures` received.
package enum SignatureResponse: Sendable {
    /// The upload was accepted with no failures.
    case uploaded
    /// The server refused a signature, with its error code when it gave one.
    case refused(ErrorCode?)
    /// The read-back shows every signature.
    case visible
    /// The read-back misses at least one signature.
    case missing
}
