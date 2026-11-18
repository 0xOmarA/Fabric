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
/// Devices whose servers failed are claimed again: when the response opened a channel the remaining devices are
/// asked once more at once, and a response in which every device failed is a transient failure retried under
/// the central backoff (at once when the network returns), so a dead server costs a bounded number of requests.
/// A device that got no usable key and is still owed a room key (`OwedDevices`: listed, without a channel, a current
/// or kept key owing it a share after the `m.no_olm` notice that said the key follows) is claimed again by the same
/// intent after a pause of 2 s, doubling to at most 600 s (`pause(afterRound:)`), until a key comes or it no longer
/// qualifies (the audit's B-3); one intent carries it, so it has one claim in flight. Every channel the recording opens
/// is told to `opened`, which queues the late shares owed to that device (`OwedShareWake`): a claim that succeeds only
/// after retries still delivers the keys its first attempt could not.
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

    /// The first pause before claiming again for devices that got no key.
    package static let firstOwedPause = Duration.seconds(2)
    /// The longest pause before claiming again for devices that got no key.
    package static let longestOwedPause = Duration.seconds(600)

    /// The claiming device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The identity gate session creation waits for.
    private let custody: any OutboundCustody

    /// What learns of the channels a claim opened: the late shares owed to those devices (`OwedShareWake`).
    private let opened: any OpenedChannels

    /// A kind claiming for `device` through `sender`, gated by `custody`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody, opened: any OpenedChannels = NoOpenedChannels()) {
        self.device = device
        self.sender = sender
        self.custody = custody
        self.opened = opened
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
        if !summary.opened.isEmpty {
            try opened.channelsOpened(summary.opened, in: &txn)
        }
        var owed: [ToDeviceRecipient] = []
        for device in summary.withoutKey where try OwedDevices.awaitsChannel(device, in: txn) {
            owed.append(device)
        }
        Log.crypto.info(
            "keys claimed: \(summary.established, privacy: .public) sessions created, \(summary.withoutKey.count, privacy: .public) devices without keys (\(owed.count, privacy: .public) still owed one), \(summary.pending.count, privacy: .public) pending"
        )
        let again = summary.pending + owed
        guard !again.isEmpty else {
            return .succeeded
        }
        if !summary.pending.isEmpty, summary.established > 0 {
            return .next(.claim, ClaimKeysPayload(devices: again, round: payload.round))
        }
        let round = payload.round + 1
        let pause = Self.pause(afterRound: round)
        Log.crypto.notice(
            "\(again.count, privacy: .public) devices still owed a key are claimed again in \(pause.components.seconds, privacy: .public) s (round \(round, privacy: .public))"
        )
        return .nextAfter(.claim, ClaimKeysPayload(devices: again, round: round), pause: pause)
    }

    /// The pause before claiming again after `round` rounds that opened no channel: 2 s, doubling, at most 600 s.
    package static func pause(afterRound round: Int) -> Duration {
        let doublings = min(max(round - 1, 0), 10)
        return min(firstOwedPause * (1 << doublings), longestOwedPause)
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
/// `{"devices": [recipient...], "round": n?}`, `round` absent for 0.
package struct ClaimKeysPayload: IntentPayload {
    /// The devices, one key each.
    package let devices: [ToDeviceRecipient]
    /// The rounds in a row that opened no channel; 0 for a first claim.
    package let round: Int

    /// A claim for `devices` after `round` rounds that opened no channel.
    package init(devices: [ToDeviceRecipient], round: Int = 0) {
        self.devices = devices
        self.round = round
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        devices = try json.member("devices").elements().map { view throws(JSONDecodingError) in try ToDeviceRecipient(json: view) }
        round =
            switch json["round"] {
            case .some: try json.decode(Int.self, at: "round")
            case .none: 0
            }
        guard round >= 0 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.claimKeys.round")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [JSONObject.Member(key: "devices", value: .array(devices.map { $0.jsonValue() }))])
        if round > 0 {
            object["round"] = .number(JSONNumber(Int64(round)))
        }
        return .object(object)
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
