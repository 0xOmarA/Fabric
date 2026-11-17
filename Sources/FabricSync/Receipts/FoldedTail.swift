internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Where a receipt or the read marker of the main timeline lands when nothing after its target draws a row (the owner's
/// report R18): on the newest event this Mac holds in the room, so the server's count and the person's other devices
/// stop counting what this Mac has shown read. A person who has read to the bottom of a conversation whose newest events
/// are reactions, edits or references (`FoldedEvents`), or their own events, has read everything the conversation holds;
/// a target followed by anything else, a message, an activity line, a gap or a thread's reply, stays where it is, so
/// nothing is marked read that the person was not shown.
///
/// ```swift
/// let placed = try FoldedTail.extending(target, own: own, in: txn)
/// ```
enum FoldedTail {
    /// Events walked after a target at most; a longer tail keeps the target.
    static let limit = 1_000

    /// The newest event after `target` in its room's main sequence that `own` did not send, when every event after
    /// `target` is no message of its own or is `own`'s; `target` otherwise, and when none follows.
    static func extending(_ target: PlacedMarkerEvent, own: UserNid?, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PlacedMarkerEvent {
        guard let main = try txn.query(MainSequenceQuery.ofRoom, target.roomNid).first?.sequence else {
            return target
        }
        var newest: ScopeEvent?
        var walked = 0
        var page = try txn.query(MainItemsNewestQuery.page, main)
        while !page.isEmpty {
            for row in page {
                guard row.key > target.key else {
                    return newest.map { PlacedMarkerEvent(room: target.room, roomNid: target.roomNid, event: $0.nid, key: $0.key) } ?? target
                }
                walked += 1
                guard walked <= limit, case .event(let event) = row.content else {
                    return target
                }
                let sentByOwn = own == event.sender
                guard try sentByOwn || folds(event, in: txn) else {
                    return target
                }
                if newest == nil, !sentByOwn {
                    newest = event
                }
            }
            guard page.count == MainItemsNewestQuery.pageSize, let oldest = page.last else {
                break
            }
            page = try txn.query(MainItemsBeforeQuery.page, Parameters(main, oldest.key))
        }
        return target
    }

    /// Whether `event` is no message of its own and draws no row (`FoldedEvents`): by its type, as an edit or a
    /// redaction by its relation in the clear, and, encrypted, by its decrypted type or, before its key, its clear
    /// relation. A redacted message draws its "deleted" row, so it is not one.
    static func folds(_ event: ScopeEvent, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard event.category == .message else {
            return false
        }
        if event.type == "m.room.redaction" || FoldedEvents.folds(type: event.type) {
            return true
        }
        guard event.redaction == .none else {
            return false
        }
        let relation = try? JSONDocument.parse(event.raw).root["content"]?["m.relates_to"]?.decode(String.self, at: "rel_type")
        if relation == "m.replace" {
            return true
        }
        guard event.type == "m.room.encrypted", FoldedEvents.foldsUnreadable(relation: relation) else {
            return false
        }
        guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(event.nid, in: txn) else {
            return true
        }
        guard let contents = try? decrypted.payload.contents() else {
            return true
        }
        return FoldedEvents.folds(type: contents.type.rawValue)
    }
}
