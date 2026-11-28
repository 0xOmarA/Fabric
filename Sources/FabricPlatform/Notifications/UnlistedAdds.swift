package import FabricCore
package import FabricNotify

/// The notifications a presenter added that Notification Center does not list yet, which its delivered list still
/// reports, for at most `grace` after each add.
///
/// macOS completes `UNUserNotificationCenter.add` once it has taken the request, but lists the notification in
/// `getDeliveredNotifications` only when its own processing ends (Focus resolution, summarisation, indexing), which
/// took up to 0.9 s on the owner's Mac under load (acceptance E8, 2026-11-13). The reconciler reads a delivered row the
/// list lacks as one the user dismissed (PN 1.8.3 step 4), and a pass that ran in that interval recorded the
/// notification it had just added as dismissed, after which the next pass removed it as no longer live: a message was
/// notified and taken away again within milliseconds, around handovers, where passes follow each other closely. So the
/// presenter reports its own adds as delivered until the center lists them, and only `grace` long: a notification the
/// center has still not listed by then is read as the center says. A removal forgets the add at once.
///
/// ```swift
/// var unlisted = UnlistedAdds()
/// unlisted.added(entry, at: clock.now)
/// let delivered = unlisted.merged(with: listed, at: clock.now)   // listed, plus what the center has yet to list
/// ```
package struct UnlistedAdds: Sendable {
    /// How long an add the center does not list is still reported as delivered.
    package static let grace: Duration = .seconds(10)

    /// Each add not yet listed, with when it completed.
    private var adds: [NotificationIdentifier: Pending] = [:]

    /// None.
    package init() {}

    /// Notes that `notification` was added at `now`.
    package mutating func added(_ notification: DeliveredNotification, at now: ClockReading) {
        adds[notification.identifier] = Pending(notification: notification, at: now)
    }

    /// Forgets the adds of `identifiers`, which the presenter removed.
    package mutating func removed(_ identifiers: [NotificationIdentifier]) {
        for identifier in identifiers {
            adds[identifier] = nil
        }
    }

    /// The center's list `listed` at `now`, followed by the adds it does not list yet that are younger than `grace`, in
    /// identifier order. Adds the center lists, or that are older, are forgotten.
    package mutating func merged(with listed: [DeliveredNotification], at now: ClockReading) -> [DeliveredNotification] {
        guard !adds.isEmpty else {
            return listed
        }
        let shown = Set(listed.map(\.identifier))
        adds = adds.filter { identifier, pending in !shown.contains(identifier) && pending.at.duration(to: now) < Self.grace }
        return listed + adds.values.map(\.notification).sorted { $0.identifier.rawValue < $1.identifier.rawValue }
    }

    /// Whether an add of `identifier` younger than `grace` still waits for the center to list it at `now`: a replacement
    /// of it given to the center before that listing is lost with the first add (C-221).
    package func awaitsListing(_ identifier: NotificationIdentifier, at now: ClockReading) -> Bool {
        guard let pending = adds[identifier] else {
            return false
        }
        return pending.at.duration(to: now) < Self.grace
    }

    /// How many adds wait to be listed (tests and diagnostics).
    package var count: Int {
        adds.count
    }
}

/// One add not yet listed.
private struct Pending: Sendable {
    /// The entry the delivered list reports for it.
    let notification: DeliveredNotification
    /// When the add completed.
    let at: ClockReading
}
