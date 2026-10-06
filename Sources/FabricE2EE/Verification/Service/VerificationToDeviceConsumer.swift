internal import FabricCore
internal import FabricProtocol
package import FabricStore
internal import os

/// Hands the to-device events of verification and secret sharing to their owners inside the batch transaction
/// (EI 1.16 routing table): `m.key.verification.*` to the verification service, `m.secret.send` to the secret
/// receipt and, once stored, to the flows waiting for it.
///
/// Before each event it commits the timeout of flows whose deadline passed on the homeserver clock, so an owner
/// that took over after a handover never answers a flow past its deadline (EI 1.24, R2-NOTIFICATIONS-13).
///
/// ```swift
/// let ingest = CryptoIngest(device: own, creator: creator, sources: sources,
///                           consumers: [VerificationToDeviceConsumer(service: service, receipt: receipt)])
/// ```
package struct VerificationToDeviceConsumer: ToDeviceConsumer {
    /// The flows.
    private let service: VerificationService
    /// The secret receipt.
    private let receipt: SecretReceipt

    /// A consumer applying events to `service` and secrets through `receipt`.
    package init(service: VerificationService, receipt: SecretReceipt) {
        self.service = service
        self.receipt = receipt
    }

    /// The eight framework event types and `m.secret.send`.
    package var eventTypes: Set<String> {
        Set(VerificationEventType.allCases.map(\.wireValue) + ["m.secret.send"])
    }

    /// Applies one event.
    package func consume(_ event: IngestedToDevice, in txn: inout WriteTransaction) throws(StoreFailure) {
        if case .known(let now) = service.clock.now() {
            try service.expireDue(now: now, in: &txn)
        }
        if event.type.rawValue == "m.secret.send" {
            if case .stored(let name) = try receipt.accept(event.content, from: event.sender, channel: event.channel, in: &txn) {
                try service.secretStored(name, in: &txn)
            }
            return
        }
        guard let type = VerificationEventType(wireValue: event.type.rawValue) else {
            return
        }
        try service.receive(toDevice: type, sender: event.sender, content: event.content, in: &txn)
    }
}
