internal import FabricStore

/// What the counted events of one scope add up to, the arithmetic both the incremental path and the rescan
/// share (DC 4.1 "one set of per-key formula functions").
///
/// Counts saturate instead of trapping: a tally never comes near `Int.max` in practice (a scope stops counting
/// at the cap), and saturation keeps the arithmetic total.
struct ScopeTally: Sendable, Equatable {
    /// Counted events.
    private(set) var unread: Int
    /// Counted events whose decision notifies.
    private(set) var notify: Int
    /// Counted events whose decision highlights.
    private(set) var highlight: Int
    /// Counted events that are undecryptable (the envelope rule applied).
    private(set) var undecryptable: Int

    /// Nothing counted.
    static let zero = ScopeTally(unread: 0, notify: 0, highlight: 0, undecryptable: 0)

    /// A tally of the given counts.
    init(unread: Int, notify: Int, highlight: Int, undecryptable: Int) {
        self.unread = unread
        self.notify = notify
        self.highlight = highlight
        self.undecryptable = undecryptable
    }

    /// Whether no event is counted, so a thread scope keeps no row.
    var isEmpty: Bool { unread == 0 && notify == 0 && highlight == 0 }

    /// Adds one counted event.
    mutating func add(_ event: CountedEvent) {
        unread = Self.plus(unread, 1)
        notify = Self.plus(notify, event.notify == .notifies ? 1 : 0)
        highlight = Self.plus(highlight, event.highlight == .highlights ? 1 : 0)
        undecryptable = Self.plus(undecryptable, event.decryption == .undecryptable ? 1 : 0)
    }

    /// Adds one counted event to a scope over the cap: `unread` stays at the cap, notify, highlight and the
    /// undecryptable count keep growing as lower bounds (DC 11.4).
    mutating func addBeyondCap(_ event: CountedEvent) {
        notify = Self.plus(notify, event.notify == .notifies ? 1 : 0)
        highlight = Self.plus(highlight, event.highlight == .highlights ? 1 : 0)
        undecryptable = Self.plus(undecryptable, event.decryption == .undecryptable ? 1 : 0)
    }

    /// The sum of two tallies (the room total).
    func adding(_ other: ScopeTally) -> ScopeTally {
        ScopeTally(
            unread: Self.plus(unread, other.unread), notify: Self.plus(notify, other.notify),
            highlight: Self.plus(highlight, other.highlight), undecryptable: Self.plus(undecryptable, other.undecryptable))
    }

    /// The tally with the server's notification counts as a floor of notify and highlight (DC 11.3, U1).
    func floored(by hint: ServerCountHint) -> ScopeTally {
        ScopeTally(
            unread: unread, notify: max(notify, hint.notifications), highlight: max(highlight, hint.highlights),
            undecryptable: undecryptable)
    }

    /// Saturating addition.
    private static func plus(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }
}

/// One event that counts as unread, with what its push decision adds (DC 11.3).
struct CountedEvent: Sendable, Equatable {
    /// Whether the decision notifies (the provisional decision for an undetermined one, PN 1.6.3).
    let notify: NotifyEffect
    /// Whether the decision highlights.
    let highlight: HighlightEffect
    /// Whether the event was classified by its envelope because it is undecryptable.
    let decryption: DecryptionEffect
}

/// Whether a counted event notifies.
enum NotifyEffect: Sendable, Equatable {
    /// It notifies.
    case notifies
    /// It is silent.
    case silent
}

/// Whether a counted event highlights.
enum HighlightEffect: Sendable, Equatable {
    /// It highlights.
    case highlights
    /// It does not.
    case plain
}

/// How a counted event was read.
enum DecryptionEffect: Sendable, Equatable {
    /// Clear or decrypted content.
    case readable
    /// Undecryptable: classified as its envelope (attack R1-B13).
    case undecryptable
}

/// The server's `unread_notifications` of a room, used only as a floor (`server_hint`, DC 11.3, U1).
struct ServerCountHint: Sendable, Equatable {
    /// `notification_count`, zero when absent.
    let notifications: Int
    /// `highlight_count`, zero when absent.
    let highlights: Int
}
