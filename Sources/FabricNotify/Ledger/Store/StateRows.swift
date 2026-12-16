internal import FabricStore

/// `notify_state` and `notify_prefs`: the decision counter, the store tag and the account's notification
/// preferences, created on first use with the defaults of PN 1.12 (delivery on, full previews, public receipts).
struct LedgerStateRow: Sendable, Equatable, SQLRowDecodable {
    /// The next `decision_seq`.
    let nextDecisionSeq: Int64
    /// The store tag in every identifier.
    let storeTag: StoreTag
    /// "Notifications on this Mac".
    let delivery: DeviceDelivery
    /// The privacy level.
    let privacy: NotificationPrivacy

    /// Decodes `next_decision_seq, store_tag, device_delivery, privacy`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nextDecisionSeq = try row.int64(0)
        do {
            storeTag = try StoreTag(try row.text(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        delivery = try row.code(DeviceDelivery.self, 2)
        privacy = try row.code(NotificationPrivacy.self, 3)
    }

    /// A row from its parts.
    private init(nextDecisionSeq: Int64, storeTag: StoreTag, delivery: DeviceDelivery, privacy: NotificationPrivacy) {
        self.nextDecisionSeq = nextDecisionSeq
        self.storeTag = storeTag
        self.delivery = delivery
        self.privacy = privacy
    }

    /// The row as a pass under `profile` applies it: a silent owner's delivery reads `off` (agent access 2.4).
    func posting(_ profile: PostingProfile) -> LedgerStateRow {
        LedgerStateRow(nextDecisionSeq: nextDecisionSeq, storeTag: storeTag, delivery: profile.delivery(applying: delivery), privacy: privacy)
    }
}

/// Ledger preferences, decision order and read horizons.
enum LedgerStateSQL {
    /// Reads the state and preferences together.
    /// Once per ledger transaction.
    /// The one row of each table.
    static let current: some HotQuery<NoBindings, LedgerStateRow> = NotifyModule.hotQuery(
        """
        SELECT s.next_decision_seq, s.store_tag, p.device_delivery, p.privacy
        FROM notify_state AS s JOIN notify_prefs AS p ON p.id = 1 WHERE s.id = 1
        """
    )

    /// Creates the state row on first use.
    /// The state row, with the store's tag.
    /// Binds the store tag.
    static let create: some StoreStatement<String> = NotifyModule.statement(
        "INSERT OR IGNORE INTO notify_state (id, next_decision_seq, store_tag) VALUES (1, 1, ?1)"
    )

    /// Creates the preference row on first use.
    /// The preferences with their defaults.
    static let createDefaultPreferences: some StoreStatement<NoBindings> = NotifyModule.statement(
        "INSERT OR IGNORE INTO notify_prefs (id, device_delivery, privacy, receipt_visibility) VALUES (1, 1, 1, 1)"
    )

    /// Moves the decision counter.
    /// Once per ledger transaction that decides.
    /// Sets the next value.
    /// Binds the next value.
    static let setDecisionSequence: some HotStatement<Int64> = NotifyModule.hotStatement("UPDATE notify_state SET next_decision_seq = ?1 WHERE id = 1")

    /// Reads a room's horizon.
    /// Runs per dirty room.
    /// Binds the room.
    static let roomHorizon: some HotQuery<RoomNid, HorizonRow> = NotifyModule.hotQuery(
        "SELECT horizon_key, cause, membership_epoch FROM notify_horizon WHERE room_nid = ?1"
    )

    /// Writes a room's horizon.
    /// Runs when a horizon moves.
    /// Inserts or replaces the row.
    /// Room, key, cause, commit, membership epoch.
    static let upsertHorizon: some HotStatement<Parameters<RoomNid, [UInt8], HorizonCause, Int64, Int64>> = NotifyModule.hotStatement(
        """
        INSERT INTO notify_horizon (room_nid, horizon_key, cause, set_commit, membership_epoch) VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT (room_nid) DO UPDATE SET horizon_key = excluded.horizon_key, cause = excluded.cause,
          set_commit = excluded.set_commit, membership_epoch = excluded.membership_epoch
        """
    )
}

/// Changes the preferences (`NotificationSettingsEditor`'s local switches, PN 1.12).
enum PrefsWrite: NotifyStatement {
    /// "Notifications on this Mac".
    case delivery
    /// The privacy level.
    case privacy
    /// The receipt visibility.
    case receipts

    /// The code.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .delivery: "UPDATE notify_prefs SET device_delivery = ?1 WHERE id = 1"
        case .privacy: "UPDATE notify_prefs SET privacy = ?1 WHERE id = 1"
        case .receipts: "UPDATE notify_prefs SET receipt_visibility = ?1 WHERE id = 1"
        }
    }
}

/// One `notify_horizon` row.
struct HorizonRow: Sendable, Equatable, SQLRowDecodable {
    /// The inclusive horizon: events whose main key is at least this are eligible.
    let key: [UInt8]
    /// Why it is there.
    let cause: HorizonCause
    /// The room's membership epoch when it was set.
    let membershipEpoch: Int64

    /// Decodes `horizon_key, cause, membership_epoch`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.blob(0)
        cause = try row.code(HorizonCause.self, 1)
        membershipEpoch = try row.int64(2)
    }

    /// A row from its parts.
    init(key: [UInt8], cause: HorizonCause, membershipEpoch: Int64) {
        self.key = key
        self.cause = cause
        self.membershipEpoch = membershipEpoch
    }

    /// Whether a main-sequence key is eligible (at or above the horizon, compared as stored bytes).
    func admits(_ order: [UInt8]) -> Bool {
        !order.lexicographicallyPrecedes(key)
    }
}
