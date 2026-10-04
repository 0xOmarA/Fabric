package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// Creates `e2ee.sendToDevice` intents inside the caller's transaction (EI 1.15): Olm-encrypted events for
/// devices, and plaintext events, split so one request carries at most 100 devices or about 60 KiB.
///
/// Every intent's ID is also its batch: a caller that tracks shares (`key_share.batch_id`) records the
/// returned IDs, and the intent marks those shares sent when the server accepts its request.
///
/// ```swift
/// let outbox = ToDeviceOutbox(creator: IntentCreator(kinds: registry))
/// let batches = try outbox.sendEncrypted(type: roomKey, content: content, to: recipients, in: &txn)
/// ```
package struct ToDeviceOutbox: Sendable {
    /// Devices per request.
    package static let devicesPerRequest = 100
    /// The approximate body size a request stays under.
    package static let bytesPerRequest = 60 * 1024
    /// The bytes an Olm payload adds around its content: addressing, keys and this device's signed keys.
    private static let payloadOverhead = 900

    /// Creates the intents.
    private let creator: IntentCreator

    /// An outbox creating its intents through `creator`, whose registry holds `SendToDeviceKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Queues `type` with `content`, Olm-encrypted for each of `recipients`; returns the intent IDs in order.
    @discardableResult
    package func sendEncrypted(
        type: EventType, content: JSONValue, to recipients: [ToDeviceRecipient], dependencies: [IntentDependency] = [],
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> [IntentID] {
        let perRecipient = (content.encoded().count + Self.payloadOverhead) * 4 / 3 + 200
        let size = max(1, min(Self.devicesPerRequest, Self.bytesPerRequest / max(perRecipient, 1)))
        return try chunks(recipients, size: size).map { chunk throws(StoreFailure) in
            try insert(.encrypted(type: type, content: content, recipients: chunk), dependencies: dependencies, in: &txn)
        }
    }

    /// Queues plaintext `messages` of `type`; returns the intent IDs in order.
    @discardableResult
    package func sendPlaintext(
        type: EventType, messages: [PlaintextToDevice], dependencies: [IntentDependency] = [], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> [IntentID] {
        let largest = messages.map { $0.content.encoded().count + 200 }.max() ?? 1
        let size = max(1, min(Self.devicesPerRequest, Self.bytesPerRequest / largest))
        return try chunks(messages, size: size).map { chunk throws(StoreFailure) in
            try insert(.plaintext(type: type, messages: chunk), dependencies: dependencies, in: &txn)
        }
    }

    /// Inserts one intent whose ID is its batch.
    private func insert(
        _ message: ToDeviceMessage, dependencies: [IntentDependency], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> IntentID {
        let id = IntentID.random()
        let trace = TraceID.random()
        _ = try creator.insert(
            NewIntent<SendToDeviceKind>(
                id: id, payload: SendToDevicePayload(batch: id, trace: trace, message: message, stage: .planned),
                key: IdempotencyKey(kind: SendToDeviceKind.id, natural: id.bytes), source: .internalWork,
                dependencies: dependencies, trace: trace),
            in: &txn)
        return id
    }

    /// `items` in consecutive chunks of at most `size`.
    private func chunks<Item>(_ items: [Item], size: Int) -> [[Item]] {
        stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }
}
