package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.answerSecrets` (EI 1.24 "Answering secret requests", C70): answers the open `m.secret.request`s the
/// batch recorded in `incoming_request`.
///
/// A requester that is an own device this Mac trusts (`OwnTrustedDevices`: listed with its first keys and
/// cross-signed under a master key this Mac holds or verified itself), gets an Olm-encrypted `m.secret.send` with the held key (after a key claim when no Olm
/// session to it exists); any other requester is refused and logged, and so is a request for a secret this
/// device does not hold. Requests from devices not stored yet stay open until their list arrives. A request is
/// decided only once the own device list is fresh and no verification flow of this device with the requester is
/// open (CR-W12-30): a new device asks for the secrets as soon as its MACs pass, while this device is still
/// uploading its signature of the new device and has not read it back, and deciding then would refuse the device
/// it is verifying. Either owner drains it (`anyOwner`), as the app or the agent answers.
///
/// ```swift
/// try jobs.register(AnswerSecretRequestsJob(device: own, creator: creator))
/// ```
package struct AnswerSecretRequestsJob: DeferredJob {
    /// `e2ee.answerSecrets`.
    package static let name = JobName("e2ee.answerSecrets")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 4, like the key-request answers.
    package static let priority = JobPriority.normal
    /// Requests answered per chunk.
    static let requestsPerChunk: Int64 = 20

    /// This device.
    private let device: OwnDevice
    /// Creates the to-device and claim intents.
    private let creator: IntentCreator

    /// A job answering for `device`, creating intents through `creator` (whose registry holds `SendToDeviceKind`
    /// and `ClaimKeysKind`).
    package init(device: OwnDevice, creator: IntentCreator) {
        self.device = device
        self.creator = creator
    }

    /// Whether any secret request from a stored own device is open.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Int64> {
        guard case .interned(let user) = try snapshot.lookup(device.user),
            !(try snapshot.query(OpenSecretRequests.answerable, Parameters(user, Int64(1)))).isEmpty
        else {
            return .drained
        }
        return .chunk(Self.requestsPerChunk)
    }

    /// Nothing to do off the transaction.
    package func compute(_ plan: Int64) async throws(JobFailure) -> Int64 {
        plan
    }

    /// Answers or refuses the next open requests.
    package func commit(_ output: Int64, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        guard case .interned(let user) = try txn.lookup(device.user) else {
            return .drained
        }
        let open = try txn.query(OpenSecretRequests.answerable, Parameters(user, output))
        guard !open.isEmpty else {
            return .drained
        }
        for request in open {
            guard case .found(let requester) = try DeviceStore.device(request.requester, of: user, in: txn) else {
                continue
            }
            switch try answer(request, from: requester, in: &txn) {
            case .closed(let state):
                try txn.execute(
                    SecretRequestClose.close, Parameters(state, request.requester.rawValue, request.requestID), effect: .bookkeeping)
            case .sending(let batch):
                // Answered once the answer left (`IncomingRequestStore.delivered`); `AnswerRequestsJob` marks one that never
                // did undelivered.
                try IncomingRequestStore.answering(requester: request.requester, requestID: request.requestID, batch: batch, in: &txn)
            }
        }
        return .progressed(processed: open.count)
    }

    /// Answers one request: the state it ends in, or the intent sending the secret.
    private func answer(_ request: OpenSecretRequest, from requester: StoredDevice, in txn: inout WriteTransaction)
        throws(StoreFailure) -> AnswerEnd
    {
        guard requester.id != device.device, case .trusted = try OwnTrustedDevices.standing(of: requester, owner: device, in: txn) else {
            Log.verification.notice("secret request from an own device this Mac does not trust refused")
            return .closed(.refused)
        }
        guard let usage = request.name.privateKeyUsage, case .found(let held) = try PrivateKeyStore.key(usage, in: txn) else {
            Log.verification.info("secret request for a secret this device does not hold refused")
            return .closed(.refused)
        }
        let recipient = ToDeviceRecipient(user: device.user, device: requester)
        let claims = try OlmChannels(creator: creator).claim(try OlmChannels.withoutSession([recipient], in: txn), in: &txn)
        let batches = try ToDeviceOutbox(creator: creator).sendEncrypted(
            type: try SecretRequests.eventType("m.secret.send"),
            content: SecretSendBuilder.content(answering: request.requestID, with: held.material), to: [recipient],
            dependencies: claims.map { IntentDependency(target: $0, kind: .mustSucceedFirst) }, in: &txn)
        guard let batch = batches.first else {
            return .closed(.refused)
        }
        Log.verification.info("secret request answer queued: \(request.name.wireValue, privacy: .public)")
        return .sending(batch)
    }
}

/// One open secret request of a stored own device.
private struct OpenSecretRequest: SQLRowDecodable, Sendable {
    /// The requesting device.
    let requester: DeviceId
    /// The request ID.
    let requestID: String
    /// The secret asked for.
    let name: SecretName

    /// Decodes `requester, request_id, subject`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            requester = try DeviceId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        requestID = try row.text(1)
        name = SecretName(wireValue: String(decoding: try row.blob(2), as: UTF8.self))
    }
}

/// Open secret requests whose requester is a stored device of this account, decidable now.
private enum OpenSecretRequests: StoreQuery {
    /// Answerable now.
    case answerable

    /// The account's user and the limit.
    typealias Bindings = Parameters<UserNid, Int64>
    /// The request.
    typealias Row = OpenSecretRequest

    /// The SQL: open secret requests of stored own devices, once the own list is fresh (`list_state` 2) and no flow of
    /// this device with the requester is open (`outcome` NULL).
    var sql: StaticString {
        """
        SELECT r.requester, r.request_id, r.subject FROM incoming_request AS r
        WHERE r.state = 1 AND r.kind = 2
          AND EXISTS (SELECT 1 FROM device AS d WHERE d.user_nid = ?1 AND d.device_id = r.requester)
          AND EXISTS (SELECT 1 FROM tracked_user AS t WHERE t.user_nid = ?1 AND t.list_state = 2)
          AND NOT EXISTS (
            SELECT 1 FROM verification_flow AS f WHERE f.peer_user_nid = ?1 AND f.peer_device = r.requester AND f.outcome IS NULL)
        ORDER BY r.requester, r.request_id LIMIT ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Closes one request with its final state.
private enum SecretRequestClose: StoreStatement {
    /// The update.
    case close

    /// State, requester and request ID.
    typealias Bindings = Parameters<IncomingState, String, String>

    /// The SQL; a request cancelled meanwhile stays cancelled.
    var sql: StaticString {
        "UPDATE incoming_request SET state = ?1 WHERE requester = ?2 AND request_id = ?3 AND state = 1 AND kind = 2"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
