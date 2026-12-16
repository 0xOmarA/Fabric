package import FabricCore
package import FabricSearch
package import FabricStore
package import FabricSync
internal import Synchronization

/// Query-time mention evidence. It reads the account's current ledger and event store without changing the search file.
package final class SearchMentions: SearchMentionMatching {
    /// The signed-in user.
    package let account: UserId
    /// The bounded highlight IDs the Mentions tab can still show.
    package let highlightIDs: Set<String>
    /// The first key in the ledger's oldest millisecond. If the ledger is empty, only evicted events may fall back.
    package let olderThan: Int64
    /// Whether even a held event may fall back when it predates a full ledger.
    package let ledgerIsFull: Bool
    /// The room rules prepared during this snapshot, including the current display-name matcher.
    private let rooms = Mutex<[RoomId: MentionRoom]>([:])

    /// Reads at most the normal highlight retention limit, only for a query that asks for mentions.
    package init(account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        self.account = account
        let history = try NotificationHistory.searchHighlights(in: snapshot)
        ledgerIsFull = history.full
        olderThan = history.oldest.map { min(max(0, $0), SearchDocKey.timestampLimit) << 16 } ?? .max
        highlightIDs = Set(history.eventIDs.map(\.rawValue))
    }

    /// Checks a retained event through the Mentions tab's classifier, then applies the older rule only for eligible bodies.
    package func match(_ candidate: SearchMentionCandidate, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchMentionMatch {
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
    private func roomRules(for room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MentionRoom {
        if let known = rooms.withLock({ $0[room] }) {
            return known
        }
        let highlights = try EventHighlights.prepare(room: room, account: account, in: snapshot)
        let prepared = MentionRoom(highlights: highlights, name: highlights.olderDisplayName)
        rooms.withLock { $0[room] = prepared }
        return prepared
    }
}

/// The two mention rules for a room, prepared in the current snapshot.
private struct MentionRoom: Sendable {
    /// The same rule that classifies the tab's highlights.
    let highlights: EventHighlights
    /// The current display name, compiled for repeated body checks.
    let name: OlderMentionName
}
