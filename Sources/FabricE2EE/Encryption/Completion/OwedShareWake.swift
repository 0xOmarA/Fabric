internal import FabricCore
package import FabricStore
package import FabricWork

/// What learns which devices a key claim opened an Olm channel to (`ClaimKeysKind`'s recording transaction).
package protocol OpenedChannels: Sendable {
    /// `devices` have an Olm session since this transaction.
    func channelsOpened(_ devices: [ToDeviceRecipient], in txn: inout WriteTransaction) throws(StoreFailure)
}

/// Learns nothing: a composition with no late shares to wake.
package struct NoOpenedChannels: OpenedChannels {
    /// A wake that does nothing.
    package init() {}

    /// Nothing.
    package func channelsOpened(_ devices: [ToDeviceRecipient], in txn: inout WriteTransaction) throws(StoreFailure) {}
}

/// Queues a late share (`e2ee.completeShares`) for every room key that still owes a device a claim just opened a
/// channel to (EI 1.15, 1.17; the audit's B-3): a share `pending` or `withheldRetrying` after an `m.no_olm` notice that
/// said the key follows, of the room's current key or of a replaced one kept for it (`RetiredOutboundStore`).
///
/// A late share used to run only after a claim's first attempt (`mustAttemptFirst`). A claim that failed or timed out
/// is retried under the central `mustSucceed` backoff, and one that found no key for a device still owed one is asked
/// again at its own pace (`ClaimKeysKind.pause(afterRound:)`); either may open the channel much later, when nothing
/// shared the key and the device waited for a send an hour later. One completion per key, keyed by the session, so a
/// burst of claims queues no more than one live completion for a key.
package struct OwedShareWake: OpenedChannels {
    /// Creates the completions.
    private let creator: IntentCreator

    /// A wake creating its completions through `creator`, whose registry holds `CompleteSharesKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Queues one completion for each key that owes one of `devices`.
    package func channelsOpened(_ devices: [ToDeviceRecipient], in txn: inout WriteTransaction) throws(StoreFailure) {
        var woken: Set<String> = []
        for device in devices {
            guard case .interned(let user) = try txn.lookup(device.user) else {
                continue
            }
            for owed in try txn.query(OwedSessions.ofDevice, Parameters(user, device.device.rawValue)) where woken.insert(owed.session).inserted {
                guard let session = try? MegolmSessionId(owed.session), case .interned(let room) = try txn.identifier(of: owed.room) else {
                    continue
                }
                _ = try creator.insert(
                    NewIntent<CompleteSharesKind>(
                        id: IntentID.random(), payload: CompleteSharesPayload(room: room, session: session, purpose: .roomEvent),
                        key: IdempotencyKey(kind: CompleteSharesKind.id, naturalText: "channel|" + owed.session), source: .internalWork,
                        dependencies: [], trace: TraceID.random()),
                    in: &txn)
            }
        }
    }
}

/// The keys, current or replaced, with a share still owed to one device, each with its room.
private enum OwedSessions: StoreQuery {
    /// By device.
    case ofDevice

    /// The user and the device.
    typealias Bindings = Parameters<UserNid, String>
    /// One session.
    typealias Row = DeferredSession

    /// The SQL: `state` 1 is `pending`, 5 `withheldRetrying`.
    var sql: StaticString {
        """
        SELECT o.room_nid, s.session_id FROM key_share AS s
        JOIN outbound_megolm AS o ON o.session_id = s.session_id
        WHERE s.user_nid = ?1 AND s.device_id = ?2 AND s.state IN (1, 5)
        UNION
        SELECT r.room_nid, s.session_id FROM key_share AS s
        JOIN retired_outbound AS r ON r.session_id = s.session_id
        WHERE s.user_nid = ?1 AND s.device_id = ?2 AND s.state IN (1, 5)
        ORDER BY 1, 2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether a device still qualifies for another key claim (the audit's B-3): it is listed and its keys are not in
/// conflict, it has no Olm channel yet, and a room key, current or replaced and kept for it, still owes it a share.
enum OwedDevices {
    /// Whether `device` still waits for a channel to receive an owed key.
    static func awaitsChannel(_ device: ToDeviceRecipient, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let user) = try txn.lookup(device.user),
            try OlmSessionStore.sessions(with: device.curve25519, in: txn).isEmpty
        else {
            return false
        }
        return try !txn.query(StillOwed.listed, Parameters(user, device.device.rawValue)).isEmpty
    }
}

/// A listed device without a key conflict that a current or kept room key owes a share.
private enum StillOwed: StoreQuery {
    /// By device.
    case listed

    /// The user and the device.
    typealias Bindings = Parameters<UserNid, String>
    /// One row when owed.
    typealias Row = Int64

    /// The SQL: `listing` 1 is listed, `conflict` 1 none; share `state` 1 is `pending`, 5 `withheldRetrying`.
    var sql: StaticString {
        """
        SELECT 1 FROM device AS d
        WHERE d.user_nid = ?1 AND d.device_id = ?2 AND d.listing = 1 AND d.conflict = 1
          AND EXISTS (
            SELECT 1 FROM key_share AS s
            WHERE s.user_nid = ?1 AND s.device_id = ?2 AND s.state IN (1, 5)
              AND (EXISTS (SELECT 1 FROM outbound_megolm AS o WHERE o.session_id = s.session_id)
                OR EXISTS (SELECT 1 FROM retired_outbound AS r WHERE r.session_id = s.session_id)))
        LIMIT 1
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
