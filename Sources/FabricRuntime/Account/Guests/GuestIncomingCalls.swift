package import FabricAPI
internal import FabricCore
internal import FabricNet
package import FabricNotify
package import FabricStore

/// A guest's calls as the notification ledger reads them (ES 1.4.7's Calls row, CR-W12-74): answered and declined only
/// while the stored server facts advertise v1.2 or later.
///
/// A ring's Answer and Decline send `m.call.answer`, `m.call.reject` or `m.call.hangup`, which are not `m.room.message`;
/// `guest_access.md` lets a guest send other event types only from v1.2. The rule is the same as the window's
/// `placeCall` in `AccountCapabilities` (FabricPresentation), which the ledger cannot reach: versions not recorded yet,
/// or a server advertising only older versions, offer no calls. The facts are read in the ledger's own transaction, so
/// a refresh that records new versions decides the next ring.
///
/// ```swift
/// let ledger = NotificationLedger(configuration: LedgerConfiguration(..., incomingCalls: context.access.incomingCalls))
/// ```
package struct GuestIncomingCalls: IncomingCallOffer {
    /// The first version whose guests may send event types other than `m.room.message` (`guest_access.md`).
    package static let since = MatrixVersion(major: 1, minor: 2)

    /// The offer.
    package init() {}

    /// `answerable` while the stored facts advertise v1.2 or later; `notOffered` otherwise, unknown versions included.
    package func availability(in txn: borrowing WriteTransaction) throws(StoreFailure) -> IncomingCallAvailability {
        guard case .known(let versions) = try ServerFactsRecord.read(in: txn).values.versions, versions.advertises(atLeast: Self.since) else {
            return .notOffered
        }
        return .answerable
    }
}
