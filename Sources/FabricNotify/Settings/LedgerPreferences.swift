package import FabricCore
package import FabricStore

/// The account's local notification preferences (`notify_prefs`, PN 1.12): "Notifications on this Mac", the
/// privacy level of notification content and the receipt type Fabric sends. They are local to this Mac and never a
/// push rule; the ledger reads them inside each transaction.
///
/// ```swift
/// try LedgerPreferences.setDeviceDelivery(.off, in: &txn)
/// try LedgerPreferences.setPrivacy(.hidden, account: user, in: &txn)
/// let current = try LedgerPreferences.read(in: snapshot)
/// ```
package enum LedgerPreferences {
    /// The preferences as stored; the defaults (on, full, public) before the ledger first ran.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> NotificationPreferences {
        try snapshot.query(PrefsQuery.current, NoBindings()).first ?? .defaults
    }

    /// Switches "Notifications on this Mac".
    package static func setDeviceDelivery(_ delivery: DeviceDelivery, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(LedgerPrefsCreate.defaults, NoBindings(), effect: .bookkeeping)
        try txn.execute(PrefsWrite.delivery, delivery.rawValue, effect: effect)
    }

    /// Sets the privacy level of `account`'s notifications. A stricter level also takes back what the notifications
    /// already shown say beyond it (hostile-input B19): each live row (`pending` or `delivered`) whose text says more
    /// than the new level allows is revised, in the same transaction, to the text the ledger would build now
    /// (`NotificationText.shown(at:account:)`), a silent update the reconciler gives the operating system under the same
    /// identifier, so the banner and Notification Center show only that. A level that shows more changes nothing
    /// already shown: content a stricter level never stored cannot come back.
    package static func setPrivacy(_ privacy: NotificationPrivacy, account: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let before = try txn.query(PrefsQuery.current, NoBindings()).first?.privacy ?? NotificationPreferences.defaults.privacy
        try txn.execute(LedgerPrefsCreate.defaults, NoBindings(), effect: .bookkeeping)
        try txn.execute(PrefsWrite.privacy, privacy.rawValue, effect: effect)
        guard privacy.rawValue > before.rawValue, let state = try txn.query(LedgerStateQuery.current, NoBindings()).first else {
            return
        }
        var decisions = PresentedDecisions(next: state.nextDecisionSeq)
        for row in try txn.query(PresentedLiveQuery.all, NoBindings()) {
            guard let request = try PresentedPayload.request(of: row, in: txn) else {
                continue
            }
            let lowered = request.text.shown(at: privacy, account: AccountLabel(user: account))
            if lowered != request.text {
                try decisions.update(request.with(text: lowered), in: &txn)
            }
        }
        try decisions.finish(in: &txn)
    }

    /// Sets the receipt visibility.
    package static func setReceiptVisibility(_ visibility: ReceiptVisibility, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(LedgerPrefsCreate.defaults, NoBindings(), effect: .bookkeeping)
        try txn.execute(PrefsWrite.receipts, visibility.rawValue, effect: effect)
    }

    /// The effect of a preference write.
    private static let effect = StatementEffect.changes([.notificationLedger: [.account]])
}

/// The account's notification preferences.
package struct NotificationPreferences: Sendable, Equatable, SQLRowDecodable {
    /// "Notifications on this Mac".
    package let delivery: DeviceDelivery
    /// The privacy level.
    package let privacy: NotificationPrivacy
    /// The receipt type.
    package let receipts: ReceiptVisibility

    /// The defaults of PN 1.12.
    package static let defaults = NotificationPreferences(delivery: .on, privacy: .full, receipts: .publicReceipt)

    /// Preferences from their parts.
    package init(delivery: DeviceDelivery, privacy: NotificationPrivacy, receipts: ReceiptVisibility) {
        self.delivery = delivery
        self.privacy = privacy
        self.receipts = receipts
    }

    /// Decodes `device_delivery, privacy, receipt_visibility`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        delivery = try row.code(DeviceDelivery.self, 0)
        privacy = try row.code(NotificationPrivacy.self, 1)
        receipts = try row.code(ReceiptVisibility.self, 2)
    }
}

/// Reads the preferences.
enum PrefsQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = NotificationPreferences

    /// The SQL.
    var sql: StaticString { "SELECT device_delivery, privacy, receipt_visibility FROM notify_prefs WHERE id = 1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
