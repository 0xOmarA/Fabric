package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// Publishes this device's keys (`e2ee.uploadKeys`, EI 1.13, 1.34): the device keys while unpublished, one-time
/// keys back up to 50, a fallback key when none is published or the server reported it used, and the empty
/// confirmation that asks for the count when sync omitted it.
///
/// Steps: `generate` (local, freezing) decides the batch from the last authoritative count, draws never-reused
/// key IDs, seals the private halves into `prekey` and commits the exact body with the custody watermark it
/// advanced; `upload` waits until the Keychain mirror holds that watermark (EI 1.7), then sends the frozen
/// bytes, and its recording transaction stores the count the response carries, publishes the batch and
/// supersedes the previous fallback key at the homeserver's time of the response (EI E9). A confirmation whose
/// answer is below the low watermark continues in the same intent with a replenishing batch.
///
/// One upload exists at a time: every creator uses `UploadKeysPayload.key`, so a second request while one is
/// live is a no-op (EI 1.13 "at most one batch"). A retry after a lost response or a handover resends the
/// committed body; the keys it carries have IDs never used before, so a server that stored them skips them
/// (T1). A server answering a retry with an error is reporting broken local state: the intent fails with a
/// `fault` log and keys are never regenerated under the same IDs.
///
/// ```swift
/// try kinds.register(UploadKeysKind(device: own, sender: coordinator, custody: mirror))
/// ```
package struct UploadKeysKind: IntentKind {
    /// `e2ee.uploadKeys`.
    package static let id = IntentKindID("e2ee.uploadKeys")
    /// Keys must eventually be published.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = UploadKeysStep.generate
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent: one batch at a time by its idempotency key, not by a lane (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The device whose keys are published.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The custody mirror and identity gate the outbound steps wait for.
    private let custody: any OutboundCustody
    /// The account's homeserver clock, which stamps a fallback key's supersession when the upload's answer carried no
    /// readable `Date` (the Mac's clock standing in while the server never told its time); none outside an owner.
    private let clock: (any HomeserverClock)?

    /// A kind publishing `device`'s keys through `sender`, gated by `custody`, stamping undated answers on `clock`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody, clock: (any HomeserverClock)? = nil) {
        self.device = device
        self.sender = sender
        self.custody = custody
        self.clock = clock
    }

    /// `generate` freezes the request; `upload` is the idempotent request.
    package func placement(of step: UploadKeysStep) -> StepPlacement {
        switch step {
        case .generate: .local(.freezesRequest)
        case .upload: .remote(.idempotent, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: UploadKeysPayload) -> Lane {
        .independent
    }

    /// Generation waits for the identity gate; the upload waits for the mirror to hold the watermark of the
    /// keys it carries. Both are readiness waits: they write nothing and never park.
    package func awaitReadiness(for step: UploadKeysStep, _ payload: UploadKeysPayload) async {
        switch (step, payload.stage) {
        case (.generate, _):
            await custody.awaitOutboundAllowed()
        case (.upload, .frozen(let frozen)):
            if case .committed(let watermark) = frozen.output {
                _ = await custody.awaitMirrored(watermark)
            }
        case (.upload, .planned):
            break
        }
    }

    /// Decides and generates the batch and freezes the body.
    package func runLocal(_ step: UploadKeysStep, _ payload: UploadKeysPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<UploadKeysStep, UploadKeysPayload>
    {
        switch (step, payload.stage) {
        case (.generate, .frozen):
            return .next(.upload, payload)
        case (.generate, .planned):
            return try generate(payload.purpose, in: &txn)
        case (.upload, _):
            return .failed(.localFault)
        }
    }

    /// Sends the frozen body once the mirror holds its watermark.
    package func runRemote(_ step: UploadKeysStep, _ payload: UploadKeysPayload, trace: TraceID) async throws(RemoteFailure)
        -> UploadKeysOutcome
    {
        guard case .upload = step, case .frozen(let frozen) = payload.stage else {
            throw .classified(.localFault)
        }
        if case .committed(let watermark) = frozen.output {
            let readiness = await custody.awaitMirrored(watermark)
            guard case .mirrored = readiness else {
                throw RemoteFailure(custody: readiness)
            }
        }
        if case .fail = CrashPoint("e2ee.afterKeyBatchGenerated").reach() {
            throw .classified(.ownershipLost)
        }
        let received: Received<UploadKeysResponse>
        do {
            received = try await sender.send(
                FrozenKeysUpload(body: frozen.body), scope: device.scope, options: SendOptions(priority: .userInitiated, trace: trace))
        } catch {
            throw RemoteFailure(e2ee: error)
        }
        if case .fail = CrashPoint("e2ee.afterKeyUploadPutBeforeRecord").reach() {
            throw .classified(.ownershipLost)
        }
        return UploadKeysOutcome(
            signedCount: received.value.oneTimeKeyCounts.entries[KeyMaintenance.signedAlgorithm] ?? 0,
            serverDate: received.serverDate)
    }

    /// The instant a publication is stamped with: the answer's own `Date`, else the account clock's time (the server's
    /// estimate, or the Mac's standing in while no answer told the server's time), so a superseded fallback key is
    /// marked and expires (`PreKeyRetention.expireFallbacks`) even behind a proxy that drops the header. Unknown only
    /// before any answer, or without a clock.
    static func stamp(_ serverDate: Knowledge<ServerInstant>, clock: (any HomeserverClock)?) -> Knowledge<ServerInstant> {
        if case .known = serverDate {
            return serverDate
        }
        return clock?.now() ?? serverDate
    }

    /// Records the authoritative count and publishes the batch.
    package func record(
        _ step: UploadKeysStep, _ response: UploadKeysOutcome, _ payload: UploadKeysPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UploadKeysStep, UploadKeysPayload> {
        guard case .frozen(let frozen) = payload.stage else {
            return .failed(.localFault)
        }
        let confirmation: CountConfirmation =
            switch payload.purpose {
            case .confirmCount: .requested
            case .replenish: .none
            }
        try OneTimeKeyReportStore.record(response.signedCount, source: .uploadResponse, confirmation: confirmation, in: &txn)
        let parts = FrozenUploadParts(frozen.body)
        if case .include = parts.deviceKeys {
            try OlmAccountStore.setDeviceKeysState(.published, in: &txn)
        }
        switch (parts.fallback, Self.stamp(response.serverDate, clock: clock)) {
        case (.include, .known(let now)):
            try PreKeyRetention.removeSupersededFallbacks(in: &txn)
            try PreKeyStore.markPublished(batch: frozen.batch, now: now, in: &txn)
        case (.omit, .known(let now)):
            try PreKeyStore.markPublished(batch: frozen.batch, now: now, in: &txn)
        case (_, .confirmedAbsent), (_, .unknown), (_, .unavailable):
            try PreKeyRetention.publishWithoutSupersession(batch: frozen.batch, in: &txn)
        }
        Log.crypto.info(
            "key upload recorded: \(response.signedCount, privacy: .public) one-time keys on the server, purpose \(payload.purpose.purposeText, privacy: .public)"
        )
        // An upload that carried no one-time keys (a confirmation, or a fallback rotation planned from a count that
        // was already stale) and learned that the server holds too few continues with a replenish. Without it a
        // confirmation asked for while a rotation was live is lost: the rotation's own count said "enough", the
        // streak of omitted counts never asks again, and the device runs dry (found by W13.1's spec-minimum sweep).
        // A batch that carried keys never continues, so a server that keeps answering a low count cannot loop it.
        switch (parts.oneTimeKeys, response.signedCount < KeyBatchGeneration.lowWatermark) {
        case (.omit, true):
            return .next(.generate, UploadKeysPayload(purpose: .replenish(.asNeeded), stage: .planned))
        case (.omit, false), (.include, _):
            return .succeeded
        }
    }

    /// A rejected upload is broken local state: uploads stop and the health view shows the failed intent.
    package func interpret(_ rejection: ErrorCode, at step: UploadKeysStep) -> RejectionMeaning {
        Log.crypto.fault("key upload rejected: \(rejection.rawValue, privacy: .public); uploads stop until repaired")
        return .failure
    }

    /// Never asked: the upload is idempotent.
    package func verify(_ step: UploadKeysStep, _ payload: UploadKeysPayload, trace: TraceID) async
        -> VerificationOutcome<UploadKeysOutcome>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: UploadKeysStep, _ payload: UploadKeysPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The frozen bytes are resent as they are.
    package func resumption(of step: UploadKeysStep) -> Resumption<UploadKeysStep> {
        .resendCommittedBytes
    }

    /// Plans and generates the batch for `purpose`.
    private func generate(_ purpose: UploadPurpose, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<UploadKeysStep, UploadKeysPayload>
    {
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            Log.crypto.fault("key upload without an Olm account")
            return .failed(.localFault)
        }
        let batch = IntentID.random()
        switch try KeyBatchGeneration.plan(for: purpose, account: account, in: txn) {
        case .nothing:
            return .succeeded
        case .confirmation:
            let frozen = FrozenUpload(batch: batch, body: .object(JSONObject()), output: .noOutboundOutput)
            return .next(.upload, UploadKeysPayload(purpose: purpose, stage: .frozen(frozen)))
        case .upload(let plan):
            switch try KeyBatchGeneration.generate(plan, account: account, device: device, batch: batch, in: &txn) {
            case .generated(let frozen):
                return .next(.upload, UploadKeysPayload(purpose: purpose, stage: .frozen(frozen)))
            case .failed(let fault):
                Log.crypto.fault("key batch generation failed: \(cases: fault)")
                return .failed(.localFault)
            }
        }
    }
}

/// What the upload's response says.
package struct UploadKeysOutcome: Sendable, Equatable {
    /// Unclaimed `signed_curve25519` keys the server now holds (absent in the response means zero).
    package let signedCount: Int64
    /// The homeserver's time of the response, which stamps a fallback key's supersession (EI E9).
    package let serverDate: Knowledge<ServerInstant>
}

/// Which parts a frozen body carries, read back from the body itself so the record step needs no other state.
private struct FrozenUploadParts {
    /// Whether the body carries `device_keys`.
    let deviceKeys: Inclusion
    /// Whether the body carries a fallback key.
    let fallback: Inclusion
    /// Whether the body carries one-time keys.
    let oneTimeKeys: Inclusion

    /// The parts of `body`.
    init(_ body: JSONValue) {
        guard case .object(let object) = body else {
            deviceKeys = .omit
            fallback = .omit
            oneTimeKeys = .omit
            return
        }
        deviceKeys = object["device_keys"] == nil ? .omit : .include
        fallback = object["fallback_keys"] == nil ? .omit : .include
        switch object["one_time_keys"] {
        case .object(let keys) where !keys.members.isEmpty: oneTimeKeys = .include
        case .some, .none: oneTimeKeys = .omit
        }
    }
}
