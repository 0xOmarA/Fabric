internal import FabricCore
internal import FabricNotify
internal import FabricSearch
internal import FabricSearchEngine
internal import FabricStore
internal import FabricSync
internal import Foundation
internal import Synchronization

/// Query-time mention evidence. It reads the account's current ledger and event store without changing the search file.
final class WiredMentions: SearchMentionMatching {
    /// The signed-in user.
    let account: UserId
    /// The retained highlight IDs, as an SQL JSON set.
    let highlightIDs: String
    /// The first key in the ledger's oldest millisecond. If the ledger is empty, only evicted events may fall back.
    let olderThan: Int64
    /// Whether even a held event may fall back when it predates a full ledger.
    let ledgerIsFull: Bool
    /// The room rules prepared during this snapshot, including the current display-name matcher.
    private let rooms = Mutex<[RoomId: WiredMentionRoom]>([:])

    /// Reads at most the normal highlight retention limit, only for a query that asks for mentions.
    init(account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        self.account = account
        let history = try NotificationHistory.searchHighlights(in: snapshot)
        ledgerIsFull = history.full
        olderThan = history.oldest.map { min(max(0, $0), SearchDocKey.timestampLimit) << 16 } ?? .max
        do {
            highlightIDs = String(decoding: try JSONEncoder().encode(history.eventIDs.map(\.rawValue)), as: UTF8.self)
        } catch {
            throw .corrupt
        }
    }

    /// Checks a retained event through the Mentions tab's classifier, then applies the older rule only for eligible bodies.
    func match(_ candidate: SearchMentionCandidate, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchMentionMatch {
        let room = try roomRules(for: candidate.room, in: snapshot)
        if let event = candidate.event {
            guard let type = try? EventType(event.type), let nid = try? EventNid(event.nid) else {
                throw .corrupt
            }
            let held = HighlightCandidate(
                nid: nid, sender: candidate.sender, type: type, redaction: event.redaction, decode: event.decode, raw: event.raw)
            if try room.highlights.highlight(of: held, in: snapshot) == .highlighted {
                return .exact
            }
            guard candidate.olderBody != nil, try room.highlights.hasLegacyBody(held, in: snapshot) else {
                return .absent
            }
        }
        if let body = candidate.olderBody, room.highlights.olderBodyNames(account, sender: candidate.sender, body: body, name: room.name) {
            return .older
        }
        return .absent
    }

    /// Prepares push context and the display-name matcher at most once per room for this read.
    private func roomRules(for room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> WiredMentionRoom {
        if let known = rooms.withLock({ $0[room] }) {
            return known
        }
        let highlights = try EventHighlights.prepare(room: room, account: account, in: snapshot)
        let prepared = WiredMentionRoom(highlights: highlights, name: highlights.olderDisplayName)
        rooms.withLock { $0[room] = prepared }
        return prepared
    }
}

/// The two mention rules for a room, prepared in the current snapshot.
private struct WiredMentionRoom: Sendable {
    /// The same rule that classifies the tab's highlights.
    let highlights: EventHighlights
    /// The current display name, compiled for repeated body checks.
    let name: OlderMentionName
}
