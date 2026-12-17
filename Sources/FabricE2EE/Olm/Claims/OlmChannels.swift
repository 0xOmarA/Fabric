internal import FabricCore
internal import FabricCrypto
package import FabricStore
package import FabricWork
internal import os

/// Olm channels to other devices: which recipients lack a session, the claim intent that creates them, and
/// the session creation its recording transaction performs (EI 1.15).
///
/// ```swift
/// let channels = OlmChannels(creator: IntentCreator(kinds: registry))
/// let missing = try OlmChannels.withoutSession(recipients, in: txn)
/// let claim = try channels.claim(missing, in: &txn)   // dependents wait for it
/// ```
package struct OlmChannels: Sendable {
    /// Devices per claim request (the spec sets no limit; this keeps a request small).
    package static let devicesPerClaim = 100

    /// Creates the claim intents.
    private let creator: IntentCreator

    /// Channels creating intents through `creator`, whose registry holds `ClaimKeysKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// The recipients with no Olm session, in order.
    package static func withoutSession<Source: ReadableTransaction & ~Copyable>(
        _ recipients: [ToDeviceRecipient], in source: borrowing Source
    ) throws(StoreFailure) -> [ToDeviceRecipient] {
        var missing: [ToDeviceRecipient] = []
        for recipient in recipients where try OlmSessionStore.sessions(with: recipient.curve25519, in: source).isEmpty {
            missing.append(recipient)
        }
        return missing
    }

    /// Queues claims for `devices` in requests of at most 100; returns the intent IDs (none for no devices).
    @discardableResult
    package func claim(_ devices: [ToDeviceRecipient], in txn: inout WriteTransaction) throws(StoreFailure) -> [IntentID] {
        try stride(from: 0, to: devices.count, by: Self.devicesPerClaim).map { start throws(StoreFailure) in
            let chunk = Array(devices[start..<min(start + Self.devicesPerClaim, devices.count)])
            let id = IntentID.random()
            let natural = chunk.map { "\($0.user.rawValue)|\($0.device.rawValue)" }.sorted().joined(separator: "\n")
            let insertion = try creator.insert(
                NewIntent<ClaimKeysKind>(
                    id: id, payload: ClaimKeysPayload(devices: chunk), key: IdempotencyKey(kind: ClaimKeysKind.id, naturalText: natural),
                    source: .internalWork, dependencies: [], trace: TraceID.random()),
                in: &txn)
            switch insertion {
            case .inserted(let inserted), .alreadyPresent(let inserted), .alreadyLive(let inserted): return inserted
            }
        }
    }

    /// Creates an outbound session for every device of `outcome` that returned a key.
    static func establish(_ outcome: ClaimOutcome, account: StoredOlmAccount, in txn: inout WriteTransaction)
        throws(StoreFailure) -> EstablishSummary
    {
        var summary = EstablishSummary()
        for claim in outcome.results {
            switch claim.result {
            case .key(let oneTimeKey):
                switch try OlmSessionManager.establish(
                    with: claim.device.curve25519, oneTimeKey: oneTimeKey, account: account, in: &txn)
                {
                case .established:
                    summary.established += 1
                    summary.opened.append(claim.device)
                case .failed: summary.withoutKey.append(claim.device)
                }
            case .noKeysAvailable:
                summary.withoutKey.append(claim.device)
            case .transientFailure:
                summary.pending.append(claim.device)
            }
        }
        return summary
    }
}

/// What establishing the sessions of one claim did.
struct EstablishSummary {
    /// Sessions created.
    var established = 0
    /// The devices a session was created with.
    var opened: [ToDeviceRecipient] = []
    /// Devices without a usable key: none was left, or the one given was not validly signed.
    var withoutKey: [ToDeviceRecipient] = []
    /// Devices whose servers failed, claimed again.
    var pending: [ToDeviceRecipient] = []
}
