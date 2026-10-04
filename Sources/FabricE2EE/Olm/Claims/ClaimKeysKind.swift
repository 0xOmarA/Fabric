package import FabricAPI
package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// Claims one-time keys and creates outbound Olm sessions (`e2ee.claimKeys`, EI 1.15, 1.34).
///
/// One remote step, `claim`, issues `POST /keys/claim` (`timeout: 10000`) for the payload's devices; its
/// recording transaction creates an outbound session for every device that returned a validly signed key
/// (a fallback key included), which also advances the custody watermark, and logs the devices that had none.
/// Devices whose servers failed are claimed again: when the response made progress the remaining devices are
/// asked once more at once, and a response in which every device failed is a transient failure retried under
/// the central backoff, so a dead server costs a bounded number of requests.
///
/// ```swift
/// try kinds.register(ClaimKeysKind(device: own, sender: coordinator, custody: mirror))
/// let claim = try OlmChannels.claim(devicesWithoutSessions, in: &txn)
/// ```
package struct ClaimKeysKind: IntentKind {
    /// `e2ee.claimKeys`.
    package static let id = IntentKindID("e2ee.claimKeys")
    /// Sessions must eventually exist.
    package static let profile = RetryProfile.mustSucceed
    /// The only step.
    package static let initialStep = ClaimKeysStep.claim
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The claiming device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The identity gate session creation waits for.
    private let custody: any OutboundCustody

    /// A kind claiming for `device` through `sender`, gated by `custody`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody) {
        self.device = device
        self.sender = sender
        self.custody = custody
    }

    /// A claim is safe to repeat: a second claim only uses another key.
    package func placement(of step: ClaimKeysStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent of every other intent.
    package func lane(for payload: ClaimKeysPayload) -> Lane {
        .independent
    }

    /// Session creation is outbound state: it waits for the identity gate.
    package func awaitReadiness(for step: ClaimKeysStep, _ payload: ClaimKeysPayload) async {
        await custody.awaitOutboundAllowed()
    }

    /// No local step.
    package func runLocal(_ step: ClaimKeysStep, _ payload: ClaimKeysPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ClaimKeysStep, ClaimKeysPayload>
    {
        .failed(.localFault)
    }

    /// Claims a key for every device of the payload.
    package func runRemote(_ step: ClaimKeysStep, _ payload: ClaimKeysPayload, trace: TraceID) async throws(RemoteFailure)
        -> ClaimOutcome
    {
        let received: Received<KeysClaimResult>
        do {
            received = try await sender.send(
                KeysClaim(devices: payload.devices), scope: device.scope,
                options: SendOptions(priority: .userInitiated, trace: trace))
        } catch {
            throw RemoteFailure(e2ee: error)
        }
        let outcome = ClaimOutcome(devices: payload.devices, result: received.value)
        guard outcome.results.contains(where: { $0.result != .transientFailure }) else {
            throw .classified(.serverTransient)
        }
        return outcome
    }

    /// Creates the sessions and asks again for the devices whose servers failed.
    package func record(
        _ step: ClaimKeysStep, _ response: ClaimOutcome, _ payload: ClaimKeysPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ClaimKeysStep, ClaimKeysPayload> {
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            Log.crypto.fault("key claim recorded without an Olm account")
            return .failed(.localFault)
        }
        let summary = try OlmChannels.establish(response, account: account, in: &txn)
        Log.crypto.info(
            "keys claimed: \(summary.established, privacy: .public) sessions created, \(summary.noKeys, privacy: .public) devices without keys, \(summary.pending.count, privacy: .public) pending"
        )
        guard !summary.pending.isEmpty else {
            return .succeeded
        }
        return .next(.claim, ClaimKeysPayload(devices: summary.pending))
    }

    /// A rejected claim fails the intent; its dependents decide.
    package func interpret(_ rejection: ErrorCode, at step: ClaimKeysStep) -> RejectionMeaning {
        Log.crypto.error("key claim rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// Never asked: the claim is repeated.
    package func verify(_ step: ClaimKeysStep, _ payload: ClaimKeysPayload, trace: TraceID) async
        -> VerificationOutcome<ClaimOutcome>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: ClaimKeysStep, _ payload: ClaimKeysPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The claim is repeated as it is.
    package func resumption(of step: ClaimKeysStep) -> Resumption<ClaimKeysStep> {
        .resendCommittedBytes
    }
}

/// The persisted state of one `e2ee.claimKeys` intent: the devices to claim for. JSON form
/// `{"devices": [recipient...]}`.
package struct ClaimKeysPayload: IntentPayload {
    /// The devices, one key each.
    package let devices: [ToDeviceRecipient]

    /// A claim for `devices`.
    package init(devices: [ToDeviceRecipient]) {
        self.devices = devices
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        devices = try json.member("devices").elements().map { view throws(JSONDecodingError) in try ToDeviceRecipient(json: view) }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["devices": .array(devices.map { $0.jsonValue() })]
    }
}

/// The steps of `e2ee.claimKeys`.
package enum ClaimKeysStep: String, IntentStep {
    /// `POST /keys/claim` (remote).
    case claim
}

/// What one claim produced, per device in request order.
package struct ClaimOutcome: Sendable, Equatable {
    /// One result per claimed device.
    package let results: [DeviceClaim]

    /// The results for `devices` in `result`.
    package init(devices: [ToDeviceRecipient], result: KeysClaimResult) {
        results = devices.map { DeviceClaim(device: $0, result: ClaimResult(for: $0, in: result)) }
    }
}

/// The claim result of one device.
package struct DeviceClaim: Sendable, Equatable {
    /// The device.
    package let device: ToDeviceRecipient
    /// What the server gave for it.
    package let result: ClaimResult
}
