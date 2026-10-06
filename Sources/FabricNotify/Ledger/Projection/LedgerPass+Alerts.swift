internal import FabricCore
internal import FabricPush
internal import FabricStore

/// Notifications that are not room events (PN 1.7.3 `notify_alert`): the generation rules, the quarantine alert this
/// package raises itself, and the present and withdraw plumbing the alert sources of W8.5 call.
extension LedgerPass {
    /// The quarantine alert of a room whose health changed (PN 1.7.3): a delta quarantined in this transaction
    /// raises a generation by the rules below; a quarantine record that is gone (repair verified, DC 6.9) withdraws
    /// a shown alert.
    mutating func quarantineAlert(room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let key = AlertKey.room(room)
        let quarantined = try txn.query(QuarantineCommitQuery.ofScope, DirtyScope.room(roomId).encoded).first
        if quarantined == commit {
            let text = NotificationText.quarantinedActivity(room: try EventReads.roomLabel(room: room, roomId: roomId, in: txn))
            try raiseAlert(key, room: room, text: text, expiresAt: nil, rule: .quarantine, in: &txn)
        } else if quarantined == nil {
            try withdrawAlert(key, in: &txn)
        }
    }

    /// Raises an alert generation by the rule of its kind: with no row, generation 1; while the current generation
    /// is `shown`, nothing new; after a withdrawal, generation + 1 at once; after a dismissal, generation + 1 at once
    /// for a verification or a failed reply (a new flow or intent is a new key anyway), and for a quarantine only
    /// once the homeserver clock is at least one hour past the dismissed generation's `shown_at`, so a room whose
    /// repair has stopped re-announces at most hourly and is never silently mute (R2-NOTIFICATIONS-05).
    mutating func raiseAlert(_ key: AlertKey, room: RoomNid?, text: NotificationText, expiresAt: ServerInstant?, rule: AlertRule, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let stored = try txn.query(AlertQuery.byKey, key.bytes).first
        let homeserverNow = configuration.homeserverClock.now
        let generation: Int64
        switch (stored?.state, rule) {
        case (nil, _):
            generation = 1
        case (.shown?, _):
            return
        case (.withdrawn?, _), (.dismissed?, .always):
            generation = (stored?.generation ?? 0) &+ 1
        case (.dismissed?, .quarantine):
            guard let stored, case .known(let now) = homeserverNow, now >= stored.shownAt.advanced(by: Self.quarantineReannounce) else {
                return
            }
            generation = stored.generation &+ 1
        }
        let shownAt: ServerInstant
        switch homeserverNow {
        case .known(let now): shownAt = now
        case .confirmedAbsent, .unknown, .unavailable: shownAt = stored?.shownAt ?? ServerInstant(milliseconds: 0)
        }
        let request = try builder.alert(key: key, generation: generation, roomNid: room, text: text)
        let claim: SoundClaim = key.kind == .verificationRequest ? .live(.plain, .standard) : .silent
        draft(request, lane: .messages, claim: claim)
        try RingAlertStore.write(AlertRow(key: key, room: room, generation: generation, state: .shown, shownAt: shownAt, expiresAt: expiresAt), in: &txn)
    }

    /// Withdraws an alert's shown generation.
    mutating func withdrawAlert(_ key: AlertKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let stored = try txn.query(AlertQuery.byKey, key.bytes).first, stored.state == .shown else {
            return
        }
        try decisions.withdraw(try builder.identifier(.alert(key.kind, digest: AlertKeyDigest(of: key), generation: stored.generation)), in: &txn)
        try RingAlertStore.write(
            AlertRow(key: key, room: stored.room, generation: stored.generation, state: .withdrawn, shownAt: stored.shownAt, expiresAt: stored.expiresAt),
            in: &txn)
    }

    /// How long after a dismissed quarantine alert's present a new quarantine re-announces.
    static let quarantineReannounce: Duration = .seconds(60 * 60)
}

/// Which generation rule an alert follows after a dismissal.
enum AlertRule: Sendable, Equatable {
    /// A new generation at once (verification requests and failed replies).
    case always
    /// The hourly rule of quarantine alerts.
    case quarantine
}

/// Reads a scope's quarantine record.
enum QuarantineCommitQuery: StoreQuery {
    /// By scope.
    case ofScope

    /// The encoded scope.
    typealias Bindings = String
    /// The last quarantined commit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT last_commit FROM quarantine WHERE scope = ?1" }
    /// `notify`, reading FabricStore's table.
    var module: SchemaModuleID { .notify }
    /// Runs per room whose health changed.
    var heat: StatementHeat { .hot }
}
