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
/// (T1). A server that refuses an upload (an error code, or a 4xx without one) gets a new batch under new key IDs
/// after a growing pause (`pause(afterRefusals:)`: one minute, doubling up to an hour, never giving up): the refused
/// batch's keys are kept as published, since the server may have stored some of them and other devices may claim
/// those, its device keys stay unpublished so the next batch carries them again, and a fallback key it carried is
/// carried anew. Keys are never regenerated under the same IDs, and upkeep never stops for good on one refusal.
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
            return try generate(payload.purpose, refusals: payload.refusals, in: &txn)
        case (.upload, _):
            return .failed(.localFault)
        }
    }

    /// Sends the frozen body once the mirror holds its watermark.
    package func runRemote(_ step: UploadKeysStep, _ payload: UploadKeysPayload, trace: TraceID) async throws(RemoteFailure)
        -> UploadKeysAnswer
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
            switch RemoteFailure(e2ee: error) {
            case .rejected(let code):
                return .refused(.code(code))
            case .classified(.permanent):
                return .refused(.withoutCode)
            case let other:
                throw other
            }
        }
        if case .fail = CrashPoint("e2ee.afterKeyUploadPutBeforeRecord").reach() {
            throw .classified(.ownershipLost)
        }
        return .stored(
            UploadKeysOutcome(
                signedCount: received.value.oneTimeKeyCounts.entries[KeyMaintenance.signedAlgorithm] ?? 0,
                serverDate: received.serverDate))
    }

    /// The first pause after a refused batch.
    package static let firstRefusalPause = Duration.seconds(60)
    /// The longest pause between refused batches.
    package static let longestRefusalPause = Duration.seconds(3_600)

    /// The pause before the batch that follows `refusals` refused ones: one minute, doubling, at most an hour.
    package static func pause(afterRefusals refusals: Int) -> Duration {
        let doublings = min(max(refusals - 1, 0), 12)
        return min(firstRefusalPause * (1 << doublings), longestRefusalPause)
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

    /// Records the authoritative count and publishes the batch, or releases a refused batch and plans the next.
    package func record(
        _ step: UploadKeysStep, _ answer: UploadKeysAnswer, _ payload: UploadKeysPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UploadKeysStep, UploadKeysPayload> {
        guard case .frozen(let frozen) = payload.stage else {
            return .failed(.localFault)
        }
        let response: UploadKeysOutcome
        switch answer {
        case .stored(let stored):
            response = stored
        case .refused(let refusal):
            return try release(frozen, refusedWith: refusal, payload, in: &txn)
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

    /// Never reached for the upload, whose refusals `runRemote` answers as `.refused`; a failure for any other step.
    package func interpret(_ rejection: ErrorCode, at step: UploadKeysStep) -> RejectionMeaning {
        Log.crypto.fault("key upload step \(step.rawValue, privacy: .public) rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// Releases the refused batch `frozen` and plans the next one after the pace's pause. Its one-time keys and a
    /// fallback key it carried stay as published keys, private halves kept, since the server may have stored some
    /// before refusing; the next batch draws new IDs, carries the device keys while they are unpublished, and carries
    /// a new fallback key when the refused one did (a later publication supersedes the kept one).
    private func release(
        _ frozen: FrozenUpload, refusedWith refusal: UploadRefusal, _ payload: UploadKeysPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UploadKeysStep, UploadKeysPayload> {
        try PreKeyRetention.publishWithoutSupersession(batch: frozen.batch, in: &txn)
        let purpose: UploadPurpose =
            switch (payload.purpose, FrozenUploadParts(frozen.body).fallback) {
            case (.replenish, .include): .replenish(.rotate)
            case (let same, _): same
            }
        let refusals = payload.refusals + 1
        let pause = Self.pause(afterRefusals: refusals)
        Log.crypto.fault(
            "key upload refused (\(refusal.text, privacy: .public)), \(refusals, privacy: .public) in a row; a new batch follows in \(pause.components.seconds, privacy: .public) s"
        )
        return .nextAfter(.generate, UploadKeysPayload(purpose: purpose, stage: .planned, refusals: refusals), pause: pause)
    }

    /// Never asked: the upload is idempotent.
    package func verify(_ step: UploadKeysStep, _ payload: UploadKeysPayload, trace: TraceID) async
        -> VerificationOutcome<UploadKeysAnswer>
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

    /// Plans and generates the batch for `purpose`, after `refusals` refused batches of this intent.
    private func generate(_ purpose: UploadPurpose, refusals: Int, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<UploadKeysStep, UploadKeysPayload>
    {
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            Log.crypto.fault("key upload without an Olm account")
            return .failed(.localFault)
        }
        let batch = IntentID.random()
        let frozenPayload = { (frozen: FrozenUpload) in UploadKeysPayload(purpose: purpose, stage: .frozen(frozen), refusals: refusals) }
        switch try KeyBatchGeneration.plan(for: purpose, account: account, in: txn) {
        case .nothing:
            return .succeeded
        case .confirmation:
            let frozen = FrozenUpload(batch: batch, body: .object(JSONObject()), output: .noOutboundOutput)
            return .next(.upload, frozenPayload(frozen))
        case .upload(let plan):
            switch try KeyBatchGeneration.generate(plan, account: account, device: device, batch: batch, in: &txn) {
            case .generated(let frozen):
                return .next(.upload, frozenPayload(frozen))
            case .failed(let fault):
                Log.crypto.fault("key batch generation failed: \(cases: fault)")
                return .failed(.localFault)
            }
        }
    }
}

/// What the server answered an upload.
package enum UploadKeysAnswer: Sendable, Equatable {
    /// It stored the keys.
    case stored(UploadKeysOutcome)
    /// It refused the batch.
    case refused(UploadRefusal)
}

/// How the server refused an upload.
package enum UploadRefusal: Sendable, Equatable {
    /// With this error code.
    case code(ErrorCode)
    /// With a 4xx and no code, or an interactive-auth challenge no key upload can satisfy.
    case withoutCode

    /// The code, or a word for its absence, for the log.
    var text: String {
        switch self {
        case .code(let code): code.rawValue
        case .withoutCode: "no code"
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
