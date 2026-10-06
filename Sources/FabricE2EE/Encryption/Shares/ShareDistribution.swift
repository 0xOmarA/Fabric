internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// Turns a session's shares into to-device intents (EI 1.18, C39): pending shares to devices with an Olm
/// session become `m.room_key` messages, withheld shares whose notice is not queued become plaintext
/// `m.room_key.withheld` notices, and new deferred recipients get an `m.no_olm` notice to all their devices.
///
/// Each room-key intent carries at most 20 devices (well under the outbox's 60 KiB per request), one content per
/// first index, and its ID becomes the shares' `batch_id` in the same transaction, so the intent's recording
/// transaction marks exactly those shares sent. Notices are sent once per (session, device): a share whose
/// notice is queued is never noticed again.
///
/// ```swift
/// let distribution = ShareDistribution(creator: creator)
/// try distribution.distribute(session, room: room, plan: plan, ownCurve: curve, in: &txn)
/// ```
struct ShareDistribution {
    /// Devices per room-key request.
    static let devicesPerRoomKeyRequest = 20
    /// Devices per notice request.
    static let devicesPerNoticeRequest = 100

    /// Creates the to-device intents.
    let creator: IntentCreator

    /// Queues every share of `session` that is due: room keys to devices with a session and notices of withheld
    /// shares not noticed yet.
    func distribute(
        _ session: StoredOutboundSession, room: RoomId, plan: SharePlan, ownCurve: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let id = try SessionText.of(session.sessionId)
        let rows = try KeyShareStore.rows(of: id, in: txn)
        try queueRoomKeys(rows, session: session, id: id, room: room, plan: plan, in: &txn)
        try queueNotices(rows, session: id, room: room, plan: plan, ownCurve: ownCurve, in: &txn)
    }

    /// The pending shares of `rows` whose device has no Olm session yet, as planned devices.
    static func withoutSession(_ rows: [KeyShareRow], plan: SharePlan, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [PlannedDevice]
    {
        var missing: [PlannedDevice] = []
        for row in rows where row.progress == .pending {
            guard let planned = plan.device(row.device, of: row.user) else {
                continue
            }
            if try OlmSessionStore.sessions(with: planned.device.curve25519, in: txn).isEmpty {
                missing.append(planned)
            }
        }
        return missing
    }

    /// Queues the pending shares whose device has a session, grouped by first index.
    private func queueRoomKeys(
        _ rows: [KeyShareRow], session: StoredOutboundSession, id: FabricCore.MegolmSessionId, room: RoomId, plan: SharePlan,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        var groups: [UInt32: [(row: KeyShareRow, device: PlannedDevice)]] = [:]
        for row in rows where row.progress == .pending {
            guard let planned = plan.device(row.device, of: row.user),
                try !OlmSessionStore.sessions(with: planned.device.curve25519, in: txn).isEmpty
            else {
                continue
            }
            groups[row.fromIndex, default: []].append((row: row, device: planned))
        }
        for index in groups.keys.sorted() {
            let content = try RoomKeyContentBuilder.content(for: session, room: room, from: index)
            let entries = groups[index] ?? []
            for start in stride(from: 0, to: entries.count, by: Self.devicesPerRoomKeyRequest) {
                let chunk = entries[start..<min(start + Self.devicesPerRoomKeyRequest, entries.count)]
                let batch = try ShareIntents.insert(
                    .encrypted(type: try ShareIntents.eventType("m.room_key"), content: content, recipients: chunk.map(\.device.recipient)),
                    creator: creator, in: &txn)
                for entry in chunk {
                    try KeyShareStore.update(entry.row.with(.encrypted(batch: batch)), session: id, room: room, in: &txn)
                }
            }
        }
    }

    /// Queues one notice per withheld share whose notice is not queued yet, grouped by code.
    private func queueNotices(
        _ rows: [KeyShareRow], session: FabricCore.MegolmSessionId, room: RoomId, plan: SharePlan, ownCurve: Curve25519PublicKey,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        var groups: [String: (code: WithheldCode, entries: [(row: KeyShareRow, device: PlannedDevice)])] = [:]
        for row in rows {
            let code: WithheldCode
            switch row.progress {
            case .withheld(let withheld, .notQueued): code = withheld
            case .withheldRetrying(.notQueued): code = .noOlm
            case .pending, .encrypted, .sent, .withheld(_, .queued), .withheldRetrying(.queued): continue
            }
            guard let planned = plan.device(row.device, of: row.user) else {
                continue
            }
            groups[code.wireValue, default: (code: code, entries: [])].entries.append((row: row, device: planned))
        }
        for key in groups.keys.sorted() {
            guard let group = groups[key] else {
                continue
            }
            let content = WithheldNoticeContent.content(code: group.code, room: room, session: session, ownCurve: ownCurve)
            for start in stride(from: 0, to: group.entries.count, by: Self.devicesPerNoticeRequest) {
                let chunk = group.entries[start..<min(start + Self.devicesPerNoticeRequest, group.entries.count)]
                let messages = chunk.map { PlaintextToDevice(user: $0.device.user.id, target: .device($0.device.device.id), content: content) }
                let batch = try ShareIntents.insert(
                    .plaintext(type: try ShareIntents.eventType("m.room_key.withheld"), messages: messages), creator: creator, in: &txn)
                for entry in chunk {
                    let progress: ShareProgress =
                        switch entry.row.progress {
                        case .withheld(let code, _): .withheld(code, notice: .queued(batch))
                        case .pending, .encrypted, .sent, .withheldRetrying: .withheldRetrying(notice: .queued(batch))
                        }
                    try KeyShareStore.update(entry.row.with(progress), session: session, room: room, in: &txn)
                }
            }
        }
    }

    /// Queues one `m.no_olm` notice to all devices of each new deferred recipient; returns the intents, which no
    /// share row names.
    func queueDeferredNotices(
        _ users: [UserNamed], session: FabricCore.MegolmSessionId, room: RoomId, ownCurve: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> [IntentID] {
        guard !users.isEmpty else {
            return []
        }
        let content = WithheldNoticeContent.content(code: .noOlm, room: room, session: session, ownCurve: ownCurve)
        let messages = users.map { PlaintextToDevice(user: $0.id, target: .allDevices, content: content) }
        let type = try ShareIntents.eventType("m.room_key.withheld")
        return try stride(from: 0, to: messages.count, by: Self.devicesPerNoticeRequest).map { start throws(StoreFailure) in
            let chunk = Array(messages[start..<min(start + Self.devicesPerNoticeRequest, messages.count)])
            return try ShareIntents.insert(.plaintext(type: type, messages: chunk), creator: creator, in: &txn)
        }
    }
}

/// The content of an `m.room_key.withheld` notice for one session (S8), with a reason a person can read.
enum WithheldNoticeContent {
    /// The notice of `code` about `session` of `room`, from the device whose identity key is `ownCurve`.
    static func content(code: WithheldCode, room: RoomId, session: FabricCore.MegolmSessionId, ownCurve: Curve25519PublicKey) -> JSONValue {
        RoomKeyWithheldContent(
            algorithm: .megolmV1, roomId: room, sessionId: session, senderKey: ownCurve.base64, code: code,
            reason: reason(for: code)
        ).jsonValue()
    }

    /// The reason text of a code.
    private static func reason(for code: WithheldCode) -> String {
        switch code {
        case .unverified: "The sender's sharing policy does not share keys with this device."
        case .noOlm: "No secure channel to this device could be established yet; the key follows when it can."
        case .blacklisted: "The sender blocked this device."
        case .unauthorised: "This device is not authorised to receive the key."
        case .unavailable: "The key is not available."
        case .historyNotShared: "The key was not shared with users who joined later."
        case .unknown(let raw): raw
        }
    }
}

/// Inserts `e2ee.sendToDevice` intents whose ID is their batch (EI 1.15), as `ToDeviceOutbox` does, with chunks
/// the caller chose, so each share knows the one intent that carries it.
enum ShareIntents {
    /// Inserts one intent sending `message`; returns its ID.
    static func insert(_ message: ToDeviceMessage, creator: IntentCreator, in txn: inout WriteTransaction) throws(StoreFailure)
        -> IntentID
    {
        let id = IntentID.random()
        let trace = TraceID.random()
        _ = try creator.insert(
            NewIntent<SendToDeviceKind>(
                id: id, payload: SendToDevicePayload(batch: id, trace: trace, message: message, stage: .planned),
                key: IdempotencyKey(kind: SendToDeviceKind.id, natural: id.bytes), source: .internalWork, dependencies: [],
                trace: trace),
            in: &txn)
        return id
    }

    /// A fixed event type; a name that does not validate is a Fabric bug reported as a store invariant.
    static func eventType(_ name: String) throws(StoreFailure) -> EventType {
        do {
            return try EventType(name)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "\(name) is not an event type"))
        }
    }
}
