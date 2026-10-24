package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.uploadSignatures` (EI 1.24 step 1, 1.12, 1.34; C68): uploads a verification's cross-signing signatures, or
/// the signature of one verified pin held without one (`heldVerificationsSigned`), on the automatic lane
/// `.serial(.signatureUploads)`, which never sits behind a parked prompt, and confirms them by read-back before the
/// flow may report success (E6).
///
/// Steps: `sign` (local) builds the signed objects from the stored keys the flow fixed (or the pin names) and commits
/// them, so every attempt sends the same bytes; `upload` posts them (idempotent: a dropped response is retried with the
/// same bytes); `confirm` reads `/keys/query` and requires every signature. A read-back that misses them sends the
/// upload again, at most three times, then ends `signatureNotVisible`; a refusal (the response's `failures` or a
/// definitive rejection) ends `signatureRejected`. A flow learns either in a recording transaction; a held pin's
/// refusal is recorded in `held_signature_refusal` instead, so it is not tried again until the pin's master key or our
/// user-signing key changes. Either way the intent then ends succeeded: its subject holds the outcome, and a failed head
/// would hold every later upload of `.serial(.signatureUploads)` behind it, another flow's and an identity reset's
/// re-signing included (CR-W12-30). A held pin's confirmed signature is merged into the stored master key object and
/// the peer's device list is marked dirty, so the checklist item sees it at once and the server's copy follows.
///
/// ```swift
/// try kinds.register(UploadSignaturesKind(device: own, sender: coordinator, flows: service, creator: creator))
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
    /// Version 2 adds the held-pin payload; version 1 payloads (flows) still decode.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)
    /// Read-backs that may miss before the flow fails.
    static let missLimit = 3

    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The flows the outcome is reported to.
    private let flows: VerificationService
    /// Creates the device-list query after a held pin's signature is confirmed.
    private let creator: IntentCreator

    /// A kind for `device` sending through `sender`, reporting to `flows` (whose creator holds the kinds its
    /// effects use: `SendToDeviceKind`, `QueryKeysKind`, `ClaimKeysKind`) and re-querying through `creator`.
    package init(device: OwnDevice, sender: any RequestSender, flows: VerificationService, creator: IntentCreator) {
        self.device = device
        self.sender = sender
        self.flows = flows
        self.creator = creator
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

    /// Builds and commits the signed upload. A held pin that can no longer be signed ends the intent succeeded, since a
    /// failed head would hold `.serial(.signatureUploads)` for good (CR-W12-30): when the peer's master key or
    /// pin changed (`keyChanged`) or our user-signing key did (`keyNotHeld`) the signing is moot, and the checklist starts
    /// a new upload for the keys that are current then (their idempotency key differs); a stored object with no
    /// canonical form (`unsignable`) never becomes signable, so it is recorded as the pin's refusal, handled until one of
    /// its keys changes.
    package func runLocal(_ step: UploadSignaturesStep, _ payload: UploadSignaturesPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<UploadSignaturesStep, UploadSignaturesPayload>
    {
        guard case .sign = step else {
            return .failed(.localFault)
        }
        switch payload.subject {
        case .flow(let flowID, let targets):
            guard case .found(let flow) = try VerificationFlowStore.flow(flowID, own: device, in: txn) else {
                return .failed(.localFault)
            }
            switch try SignatureBuilder.build(targets, flow: flow.identity, own: device, in: txn) {
            case .success(let upload):
                return .next(.upload, payload.with(stage: .signed(upload), misses: payload.misses))
            case .failure(let failure):
                Log.verification.notice("signatures could not be built: \(String(describing: failure), privacy: .public)")
                try flows.report(.signaturesFailed(.signingFailed), to: flowID, in: &txn)
                return .failed(.localFault)
            }
        case .heldPin(let pin):
            switch try SignatureBuilder.buildHeld(pin, own: device, in: txn) {
            case .success(let upload):
                return .next(.upload, payload.with(stage: .signed(upload), misses: payload.misses))
            case .failure(.unsignable):
                Log.verification.notice("a held verification cannot be signed; recorded as refused")
                try HeldVerifications.recordRefusal(pin, in: &txn)
                return .succeeded
            case .failure(let failure):
                Log.verification.info("a held verification's signing became moot: \(String(describing: failure), privacy: .public)")
                return .succeeded
            }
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

    /// Records the answer: an upload goes on to its read-back; a visible read-back confirms the flow's signatures (or a
    /// held pin's, whose user's device list is queried again); a miss uploads again (bounded); a refusal fails the flow,
    /// or records the held pin's refusal, and the intent ends without holding its lane.
    package func record(
        _ step: UploadSignaturesStep, _ response: SignatureResponse, _ payload: UploadSignaturesPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UploadSignaturesStep, UploadSignaturesPayload> {
        switch response {
        case .uploaded:
            return .next(.confirm, payload)
        case .refused(let code):
            Log.verification.notice("signature upload refused by the server")
            try settle(payload.subject, as: .refused(code), in: &txn)
            return .succeeded
        case .visible:
            Log.verification.info("signature upload confirmed by read-back")
            try settle(payload.subject, as: .confirmed(Self.upload(of: payload)), in: &txn)
            return .succeeded
        case .missing:
            let misses = payload.misses + 1
            guard misses < Self.missLimit else {
                Log.verification.notice("uploaded signatures never appeared in /keys/query")
                try settle(payload.subject, as: .notVisible, in: &txn)
                return .succeeded
            }
            return .next(.upload, payload.with(stage: payload.stage, misses: misses))
        }
    }

    /// Tells the subject how its upload ended: the flow through the verification service; a held pin by its refusal
    /// record, or by a fresh query of its user's keys once the signature is visible.
    private func settle(_ subject: SignatureSubject, as end: SignatureEnd, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch (subject, end) {
        case (.flow(let flow, _), .refused(let code)):
            try flows.report(.signaturesFailed(.signatureRejected(code)), to: flow, in: &txn)
        case (.flow(let flow, _), .notVisible):
            try flows.report(.signaturesFailed(.signatureNotVisible), to: flow, in: &txn)
        case (.flow(let flow, let targets), .confirmed):
            try flows.report(.signaturesConfirmed(targets), to: flow, in: &txn)
        case (.heldPin(let pin), .refused), (.heldPin(let pin), .notVisible):
            try HeldVerifications.recordRefusal(pin, in: &txn)
        case (.heldPin(let pin), .confirmed(let upload)):
            if case .object(let users)? = upload.map(\.body), case .object(let keys)? = users[JSONKey(pin.user.rawValue)],
                let object = keys[JSONKey(pin.masterKey.base64)]
            {
                try CrossSigningKeys.adoptSigned(master: object.encoded(), of: pin.user, in: &txn)
            }
            let tracker = DeviceTracker(creator: creator)
            _ = try tracker.track([pin.user], in: &txn)
            _ = try tracker.markDirty([pin.user], in: &txn)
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

    /// The signed upload `payload` committed, if it was built.
    private static func upload(of payload: UploadSignaturesPayload) -> SignedUpload? {
        guard case .signed(let upload) = payload.stage else {
            return nil
        }
        return upload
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

/// How an upload ended, for its subject.
private enum SignatureEnd {
    /// The server refused it, with its error code when it gave one.
    case refused(ErrorCode?)
    /// Three read-backs did not show it.
    case notVisible
    /// The read-back showed it; the upload, when the payload holds it.
    case confirmed(SignedUpload?)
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
