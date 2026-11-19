package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Outgoing `m.secret.request`s for cross-signing and backup keys (EI 1.24 step 2, C68; spec "Sharing" of `secrets.md`).
///
/// One `secret_request` row per secret name, upserted with a fresh request ID each time, in its own statement:
/// a failure of one request can never roll back the verification result, which lives in another row
/// (matrix-rust-sdk#6518). The requests travel as plaintext to-device messages to the verified device only;
/// once a secret arrives, the other devices asked get a `request_cancellation`.
///
/// ```swift
/// try SecretRequests(device: own, creator: creator).request([.crossSigningSelfSigning], from: verifier, in: &txn)
/// ```
package struct SecretRequests: Sendable {
    /// This device.
    private let device: OwnDevice
    /// Creates the to-device intents.
    private let creator: IntentCreator

    /// Requests sent for `device` through `creator`, whose registry holds `SendToDeviceKind`.
    package init(device: OwnDevice, creator: IntentCreator) {
        self.device = device
        self.creator = creator
    }

    /// Asks `target` for each secret in `names`, replacing any earlier request for the same name; each request waits for
    /// the attempts of `previous` (the flow's `done`), so it never reaches the other device before this one is verified
    /// there.
    package func request(_ names: [SecretName], from target: DeviceId, after previous: [IntentID] = [], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let dependencies = previous.map { IntentDependency(target: $0, kind: .mustAttemptFirst) }
        for name in names {
            try request(name, id: TransactionId.generate().rawValue, from: target, dependencies: dependencies, in: &txn)
        }
        Log.verification.info("cross-signing secret requests queued: \(names.count, privacy: .public)")
    }

    /// Records the request and queues the addressed message together.
    func request(_ name: SecretName, id: String, from target: DeviceId, dependencies: [IntentDependency], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let content = SecretRequestContent(action: .request, requestingDeviceId: device.device, requestId: id, name: name)
        let intents = try ToDeviceOutbox(creator: creator).sendPlaintext(
            type: try Self.eventType("m.secret.request"),
            messages: [PlaintextToDevice(user: device.user, target: .device(target), content: content.jsonValue())],
            dependencies: dependencies, in: &txn)
        try txn.execute(
            SecretRequestUpsert.upsert, Parameters(name.wireValue, id, RequestState.sent, [target].jsonValue().encoded(), intents.first?.bytes),
            effect: .bookkeeping)
    }

    /// Closes the backup attempt. Its request ID will no longer admit a send or reply.
    package static func retireBackupRequest(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SecretRequestRetire.backup, SecretName.megolmBackupV1.wireValue, effect: .bookkeeping)
    }

    /// The outstanding request with `requestID`, if this device sent it and no secret answered it yet.
    package static func outstanding<Source: CryptoStateSource & ~Copyable>(
        _ requestID: String, in source: borrowing Source
    ) throws(StoreFailure) -> OutstandingLookup {
        guard let row = try source.query(SecretRequestRead.byRequest, requestID).first, row.state == .sent else {
            return .confirmedAbsent
        }
        return .found(row)
    }

    /// Marks the request for `name` fulfilled and tells the other devices asked to stop.
    package func fulfilled(_ request: OutstandingSecretRequest, answeredBy answerer: DeviceId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try Self.markFulfilled(request, in: &txn)
        let others = request.targets.filter { $0 != answerer }
        guard !others.isEmpty else {
            return
        }
        let content = SecretRequestContent(action: .requestCancellation, requestingDeviceId: device.device, requestId: request.requestID, name: nil)
        try ToDeviceOutbox(creator: creator).sendPlaintext(
            type: try Self.eventType("m.secret.request"),
            messages: others.map { PlaintextToDevice(user: device.user, target: .device($0), content: content.jsonValue()) }, in: &txn)
    }

    /// Marks the request fulfilled without sending cancellations, for an attempt with just one recipient.
    static func markFulfilled(_ request: OutstandingSecretRequest, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SecretRequestFulfil.fulfil, request.name.wireValue, effect: .bookkeeping)
    }

    /// The event type `name`.
    static func eventType(_ name: String) throws(StoreFailure) -> EventType {
        do {
            return try EventType(name)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "\(name) is not an event type"))
        }
    }
}

/// One outstanding secret request.
package struct OutstandingSecretRequest: Sendable, Equatable, SQLRowDecodable {
    /// The secret asked for.
    package let name: SecretName
    /// The request ID.
    package let requestID: String
    /// Where it stands.
    package let state: RequestState
    /// The devices asked.
    package let targets: [DeviceId]

    /// Decodes `secret_name, request_id, state, targets`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        name = SecretName(wireValue: try row.text(0))
        requestID = try row.text(1)
        state = try row.code(RequestState.self, 2)
        let encoded = try row.blob(3)
        guard let document = try? JSONDocument.parse(encoded), let devices = try? document.root.decode([DeviceId].self) else {
            throw row.failure(3, .outOfRange)
        }
        targets = devices
    }
}

/// What a transaction knows about one secret request.
package enum OutstandingLookup: Sendable, Equatable {
    /// The request is outstanding.
    case found(OutstandingSecretRequest)
    /// No outstanding request has this ID.
    case confirmedAbsent
}

/// Upserts one request by name.
private enum SecretRequestUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Name, request ID, state, targets and intent.
    typealias Bindings = Parameters<String, String, RequestState, [UInt8], [UInt8]?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO secret_request (secret_name, request_id, state, targets, intent_id) VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT (secret_name) DO UPDATE SET request_id = ?2, state = ?3, targets = ?4, intent_id = ?5
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one request by its ID.
private enum SecretRequestRead: StoreQuery {
    /// By request ID.
    case byRequest

    /// The request ID.
    typealias Bindings = String
    /// The request.
    typealias Row = OutstandingSecretRequest

    /// The SQL.
    var sql: StaticString { "SELECT secret_name, request_id, state, targets FROM secret_request WHERE request_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one request fulfilled.
private enum SecretRequestFulfil: StoreStatement {
    /// The update.
    case fulfil

    /// The name.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE secret_request SET state = 3, intent_id = NULL WHERE secret_name = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}


/// Closes an unanswered backup request.
private enum SecretRequestRetire: StoreStatement {
    /// The update.
    case backup

    /// The backup secret name.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE secret_request SET state = 4, intent_id = NULL WHERE secret_name = ? AND state = 2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
