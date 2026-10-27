import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import Foundation

/// Checks a corpus manifest against Fabric's store after sync (DESIGN.md 5.2: `designCorpusSeedsEveryListedState`
/// fails if any row is missing from Fabric's store, so a render can never pass on absent data). Every expectation is
/// read through the production read paths the surfaces use (room summaries, room facts, the relations index, the
/// decrypted payload reader, the trust reader, the outgoing repository), plus two queries of this target's own for
/// receipts and redactions, whose readers in FabricSync are internal.
@MainActor
enum CorpusPresence {
    /// The expectations of each row that Fabric's store does not meet, empty when every row is present.
    static func unmet(_ manifest: CorpusManifest, in scene: DesignScene) async throws -> [CorpusRow: [CorpusExpectation]] {
        guard let session = scene.shownSession() else {
            throw DesignSceneFailure.notSignedIn
        }
        let surface = session.surface
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.account.key)
        let failed = try await OutgoingRepository(readers: surface.readers, submissions: OutgoingSubmissions(), inbox: .none).failedItems()
        let accounts = try await scene.registeredUsers()
        var unmet: [CorpusRow: [CorpusExpectation]] = [:]
        for row in manifest.rows {
            for expectation in manifest.expectations[row] ?? [] {
                let holds: Bool
                switch expectation {
                case .failedSend(let room):
                    holds = failed.contains { $0.room == room }
                case .secondAccount(let user):
                    holds = accounts.contains(user)
                case .listedInDirectory(let room):
                    holds = try await scene.directoryLists(room)
                case .producible(let scenario):
                    holds = try await scene.canProduce(scenario)
                default:
                    holds = try await surface.readers.read { snapshot throws(StoreFailure) -> Bool in
                        try Self.holds(expectation, own: own, in: snapshot)
                    }.value
                }
                if !holds {
                    unmet[row, default: []].append(expectation)
                }
            }
        }
        return unmet
    }

    /// Whether a store expectation holds in `snapshot`.
    nonisolated static func holds(_ expectation: CorpusExpectation, own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        let facts = RoomFacts(account: own.user)
        switch expectation {
        case .room(let room, let name):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return Self.text(of: summary.displayName).contains(name)
        case .direct(let room):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.directness == .direct
        case .encrypted(let room):
            if case .encrypted = try facts.encryption(of: room, in: snapshot) { return true }
            return false
        case .unencrypted(let room):
            if case .unencrypted = try facts.encryption(of: room, in: snapshot) { return true }
            return false
        case .event(let event, _):
            if case .interned = try snapshot.lookup(event) { return true }
            return false
        case .decrypted(let event, _):
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return false
            }
            if case .decrypted = try DecryptedPayloadReader().read(reference.nid, in: snapshot) { return true }
            return false
        case .undecryptable(let event, _):
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return false
            }
            if case .decrypted = try DecryptedPayloadReader().read(reference.nid, in: snapshot) { return false }
            return true
        case .member(let user, let name, let room):
            guard case .named(let text) = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) else {
                return false
            }
            return text.revealForDisplay().contains(name)
        case .members(let room, let count):
            return try facts.members(of: room, in: snapshot).members.filter { $0.membership == .join }.count >= count
        case .reactions(let event, let count, _):
            return try RelationsRead.reactions(on: event, in: snapshot).reduce(Int64(0)) { $0 + $1.count } >= Int64(count)
        case .thread(let root, let replies, _):
            switch try RelationsRead.threadSummary(of: root, in: snapshot) {
            case .summary(let summary): return summary.knownReplies >= Int64(replies)
            case .noReplies: return false
            }
        case .edited(let event, _):
            if case .computed(let content) = try RelationsRead.effectiveContent(of: event, in: snapshot), case .edited = content.edit { return true }
            return false
        case .redacted(let event, _):
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return false
            }
            return try snapshot.query(DesignEventRedactionQuery.ofEvent, reference.nid).first?.state == 2
        case .invited(let room):
            if case .known(.invited) = try facts.ownMembership(of: room, in: snapshot) { return true }
            return false
        case .spaceChild(let space, let child):
            return try SpaceChildren.ordered(of: space, in: snapshot).contains(child)
        case .tagged(let room, let tag):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.tags.entries.contains { $0.name.wireValue == tag }
        case .accountData(let type):
            return try snapshot.query(DesignAccountDataQuery.global, type).first != nil
        case .successor(let old, let new):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: old, in: snapshot) else {
                return false
            }
            return summary.successor == new
        case .readOnly(let room):
            guard case .content(let levels) = try facts.state("m.room.power_levels", of: room, in: snapshot) else {
                return false
            }
            let eventsDefault = (try? levels.decode(Int64.self, at: "events_default")) ?? 0
            let users = levels["users"]
            let mine = users.flatMap { try? $0.decode(Int64.self, at: JSONKey(own.user.rawValue)) } ?? ((try? levels.decode(Int64.self, at: "users_default")) ?? 0)
            return mine < eventsDefault
        case .readBy(let user, let event, let room):
            guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user),
                case .interned(let reference) = try snapshot.lookup(event)
            else {
                return false
            }
            return try snapshot.query(DesignReceiptQuery.ofUser, Parameters(roomNid, userNid)).contains { $0.event == reference.nid }
        case .verified(let user):
            return try TrustReader(device: own).userIdentity(of: user, in: snapshot) == .verified
        case .verifiedThenChanged(let user):
            return try TrustReader(device: own).userIdentity(of: user, in: snapshot) == .verifiedThenChanged
        case .failedSend, .secondAccount, .listedInDirectory, .producible:
            return false
        }
    }

    /// A display name's text.
    nonisolated static func text(of name: RoomDisplayName) -> String {
        switch name {
        case .named(let text), .invitedBy(let text): text.revealForDisplay()
        case .alias(let alias): alias.rawValue
        case .heroes(let heroes, _): heroes.map { $0.revealForDisplay() }.joined(separator: ", ")
        case .empty(let former): former.map { $0.revealForDisplay() }.joined(separator: ", ")
        case .roomId(let room): room.rawValue
        }
    }
}

/// The receipts one user holds in one room, by the event each names (FabricSync's own receipt readers are internal).
enum DesignReceiptQuery: StoreQuery {
    /// Every receipt row of the user in the room.
    case ofUser

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// One row.
    typealias Row = DesignReceiptRow

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM receipt WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One receipt's event.
struct DesignReceiptRow: Sendable, SQLRowDecodable {
    /// The event the receipt names.
    let event: EventNid

    /// Decodes `event_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
    }
}

/// One event's redaction state (`RedactionState`: 2 is redacted).
enum DesignEventRedactionQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// One row.
    typealias Row = DesignRedactionRow

    /// The SQL.
    var sql: StaticString { "SELECT redaction FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One event's redaction code.
struct DesignRedactionRow: Sendable, SQLRowDecodable {
    /// The code.
    let state: Int64

    /// Decodes `redaction`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.int64(0)
    }
}

/// One global account-data document's content.
enum DesignAccountDataQuery: StoreQuery {
    /// By type.
    case global

    /// The type.
    typealias Bindings = String
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
