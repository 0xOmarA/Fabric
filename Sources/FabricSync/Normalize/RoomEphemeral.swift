package import FabricCore
package import FabricJSON
package import FabricProtocol

/// A joined room's ephemeral events, normalised (DC 6.4 "Receipts", "Ephemeral"; backbone 6.6).
///
/// `m.receipt` content is flattened into one entry per (event, type, user) and coalesced to the latest entry per
/// (user, type, thread), so one batch writes each receipt key at most once (Law 21); entries that do not decode
/// are skipped and counted. `m.typing` becomes the room's current typing set, which is never written to the store.
/// Other ephemeral types are ignored.
///
/// ```swift
/// let ephemeral = RoomEphemeral(view.ephemeral)
/// delta.receipts   // ephemeral.receipts
/// ```
package struct RoomEphemeral: Sendable, Equatable {
    /// The receipts, coalesced, in the order their keys first appeared.
    package let receipts: [Decoded<ReceiptEntry>]
    /// The users typing, when the batch carried `m.typing`.
    package let typing: TypingReport
    /// Receipt entries that did not decode.
    package let skippedReceipts: Int

    /// Normalises `events`.
    package init(_ events: [Decoded<EphemeralEvent>]) {
        var coalescer = ReceiptCoalescer()
        var typing = TypingReport.notReported
        for event in events {
            guard case .valid(let ephemeral, _) = event else {
                continue
            }
            switch ephemeral.type.rawValue {
            case "m.receipt":
                ReceiptEntry.entries(of: ephemeral.content).forEach { coalescer.add($0) }
            case "m.typing":
                typing = TypingReport(content: ephemeral.content)
            default:
                continue
            }
        }
        receipts = coalescer.entries
        self.typing = typing
        skippedReceipts = coalescer.skipped
    }

    /// No ephemeral events.
    package static let none = RoomEphemeral([])
}

/// A room's typing users as one batch reported them.
package enum TypingReport: Sendable, Equatable {
    /// The batch carried no `m.typing` for the room: the previous set stands.
    case notReported
    /// The users typing now (possibly none).
    case typing([UserId])

    /// The report of one `m.typing` content; user IDs that do not parse are dropped.
    init(content: EventContentView) {
        let users = (try? content.view.member("user_ids").elements())?.compactMap { try? $0.decode(UserId.self) } ?? []
        self = .typing(users)
    }
}

/// Keeps the latest receipt entry per (user, type, thread).
private struct ReceiptCoalescer {
    /// The latest entry per key.
    private var latest: [ReceiptKey: Decoded<ReceiptEntry>] = [:]
    /// Keys in first-seen order.
    private var order: [ReceiptKey] = []
    /// Entries that did not decode.
    private(set) var skipped = 0

    /// Adds one entry; a later entry of a key replaces the earlier one.
    mutating func add(_ entry: Decoded<ReceiptEntry>) {
        guard case .valid(let receipt, _) = entry else {
            skipped += 1
            return
        }
        let key = ReceiptKey(user: receipt.user, type: receipt.type.wireValue, thread: receipt.thread)
        if latest.updateValue(entry, forKey: key) == nil {
            order.append(key)
        }
    }

    /// The coalesced entries.
    var entries: [Decoded<ReceiptEntry>] {
        order.compactMap { latest[$0] }
    }
}

/// The coalescing key of a receipt.
private struct ReceiptKey: Hashable {
    /// The user.
    let user: UserId
    /// The receipt type's wire value.
    let type: String
    /// The thread.
    let thread: ReceiptThread
}
