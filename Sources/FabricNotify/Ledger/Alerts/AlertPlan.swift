internal import FabricCore
internal import FabricE2EE
internal import FabricStore

/// What the alert rows of the sourced kinds must become for the sources as committed (PN 1.7.3): which demands raise
/// a generation, which shown alerts are withdrawn, and the keys left shown afterwards.
///
/// It is a pure function of the demands and the alert rows (the decision journal), so an incremental run, a repair
/// and the audit's digest agree by construction:
///
/// | Row of a demanded key | Verification request | Reply not sent |
/// |-----------------------|----------------------|----------------|
/// | none | raise | raise |
/// | `shown` | keep | keep |
/// | `withdrawn` | nothing (the flow had its notification; an expiry withdrew it) | raise generation + 1 (stuck again after a retry) |
/// | `dismissed` | nothing | nothing (the user removed it; the reply waits in the app) |
///
/// A `shown` row whose key no source demands is withdrawn.
struct AlertPlan {
    /// The kinds this file derives; `quarantinedActivity` is the ledger's own.
    static let sourcedKinds: Set<AlertKind> = [.verificationRequest, .responseNotSent]

    /// Demands that present a generation, in demand order.
    let raise: [AlertDemand]
    /// Shown alerts whose source is gone, in key order.
    let withdraw: [AlertKey]
    /// The keys shown once the plan is applied, in key order.
    let shownAfter: [AlertKey]

    /// The plan for `demands` against `rows` (rows of the same kinds).
    init(demands: [AlertDemand], rows: [AlertRow]) {
        let stored = Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let demanded = Set(demands.map(\.key))
        raise = demands.filter { demand in
            switch (stored[demand.key]?.state, demand.key.kind) {
            case (nil, _), (.withdrawn?, .responseNotSent): true
            case (.shown?, _), (.dismissed?, _), (.withdrawn?, _): false
            }
        }
        withdraw = Self.ordered(rows.filter { $0.state == .shown && !demanded.contains($0.key) }.map(\.key))
        shownAfter = Self.ordered(raise.map(\.key) + rows.filter { $0.state == .shown && demanded.contains($0.key) }.map(\.key))
    }

    /// Whether the plan changes nothing.
    var isEmpty: Bool {
        raise.isEmpty && withdraw.isEmpty
    }

    /// The digest of a key list (already in key order), compared by the audit.
    static func digest(of keys: [AlertKey]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        for key in keys {
            digester.add(key.bytes)
        }
        return digester.finish()
    }

    /// `keys` in bytewise order of their stored form.
    private static func ordered(_ keys: [AlertKey]) -> [AlertKey] {
        keys.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
    }
}

/// Applies an alert plan through a ledger pass, so the decisions take the ledger's decision counter, identifiers,
/// generation rules and end-of-transaction presents. The pass is the alert sources' own, not the one the ledger ran
/// for the transaction's placements, yet the transaction's live presents still share one sound (PN 1.7.4 step 9):
/// the pass sees the sounding live present the ledger's pass recorded for the same commit (a live message of the sync
/// batch whose to-device events carried the request) and then presents a verification request silently.
extension LedgerPass {
    /// Withdraws the plan's stale alerts, then raises its demands with their texts.
    mutating func apply(_ plan: AlertPlan, in txn: inout WriteTransaction) throws(StoreFailure) {
        for key in plan.withdraw {
            try withdrawAlert(key, in: &txn)
        }
        for demand in plan.raise {
            switch demand.origin {
            case .verification(let request):
                let text = NotificationText.verificationRequest(
                    account: AccountLabel(user: configuration.account), requester: try requester(of: request, in: txn),
                    supportedMethod: request.supportedMethod)
                try raiseAlert(demand.key, room: nil, text: text, expiresAt: request.expiresAt, rule: .always, in: &txn)
            case .response(let response):
                let text = NotificationText.responseNotSent(
                    room: try EventReads.roomLabel(room: response.room, roomId: response.roomId, in: txn), reason: response.reason)
                try raiseAlert(demand.key, room: response.room, text: text, expiresAt: nil, rule: .always, in: &txn)
            }
        }
    }

    /// Who a verification alert names: another own device by its device ID; another user by the room's
    /// disambiguated name for them in an in-room request, by their user ID otherwise (and while the name is not known,
    /// PN 1.7.10); the own user whose requesting device is not known yet by the user ID.
    private func requester(of request: PendingVerification, in txn: borrowing WriteTransaction) throws(StoreFailure) -> VerificationRequester {
        if request.peer == configuration.account, let device = request.device {
            return .ownDevice(device)
        }
        guard case .inRoom(let roomId) = request.transport, case .interned(let room) = try txn.lookup(roomId),
            case .interned(let sender) = try txn.lookup(request.peer),
            case .known(let label) = try EventReads.senderLabel(room: room, sender: sender, senderId: request.peer, in: txn)
        else {
            return .user(.userId(request.peer))
        }
        return .user(label)
    }
}
