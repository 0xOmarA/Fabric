internal import FabricCore
internal import FabricJSON
internal import FabricPush
internal import FabricStore

/// An invite's stripped state as DC stores it (`room_invite.stripped`, a JSON array of stripped events, DC 9.2):
/// what the invite notification is built and evaluated from, with no fetch the invitee cannot make (N10).
struct InviteStripped {
    /// The stripped events.
    private let events: [JSONView]
    /// The account's user.
    private let ownUser: UserId

    /// The stripped state of `bytes`; bytes that do not parse hold no events.
    init(bytes: [UInt8], ownUser: UserId) {
        events = (try? JSONDocument.parse(bytes).root.elements()) ?? []
        self.ownUser = ownUser
    }

    /// The user's own `m.room.member` stripped event (the invite itself), as its own document.
    var ownMember: JSONDocument? {
        member(of: ownUser).flatMap { try? JSONDocument.parse($0.raw.bytes) }
    }

    /// Whether the user's own member event marks the invitation as a direct chat (`is_direct`).
    var isDirect: Bool {
        guard let content = member(of: ownUser)?["content"], let flag = try? content.member("is_direct").bool() else {
            return false
        }
        return flag
    }

    /// The inviter: the sender of the user's own member event.
    var inviter: UserId? {
        member(of: ownUser).flatMap { try? $0.decode(UserId.self, at: "sender") }
    }

    /// The inviter's display name from their member event in the stripped state, when it is there.
    var inviterName: UserText? {
        guard let inviter, let content = member(of: inviter)?["content"], let name = try? content.member("displayname").string(), !name.isEmpty else {
            return nil
        }
        return UserText(name)
    }

    /// The name a direct-chat invitation's banner is titled with: the inviter's display name, with their user ID after it
    /// when it reads as Fabric's own (`FabricNameLookAlike`, hostile-input B19), since that title stands alone.
    var titlingInviterName: UserText? {
        guard let inviter, let content = member(of: inviter)?["content"], let name = try? content.member("displayname").string(), !name.isEmpty else {
            return nil
        }
        return UserText(FabricNameLookAlike.reads(name) ? "\(name) (\(inviter.rawValue))" : name)
    }

    /// The room's `m.room.name`, when the stripped state carries a non-empty one.
    var roomName: UserText? {
        guard let event = event(type: "m.room.name", key: ""), let name = try? event.member("content").member("name").string(), !name.isEmpty else {
            return nil
        }
        return UserText(name)
    }

    /// The push context stripped state gives: the user's display name from the invite, nothing else known.
    func context(account: UserId) -> PushEvaluationContext {
        let name = member(of: ownUser).flatMap { try? $0.member("content").member("displayname").string() }
        return PushEvaluationContext(
            ownUserId: account, ownDisplayName: name.map { .known(UserText($0)) } ?? .confirmedAbsent, joinedMemberCount: .unknown(.partialData),
            senderPower: .unknown(.partialData), notificationPowers: .unknown(.partialData))
    }

    /// The member event of `user`.
    private func member(of user: UserId) -> JSONView? {
        event(type: "m.room.member", key: user.rawValue)
    }

    /// The last stripped event of `type` and state key `key`.
    private func event(type: String, key: String) -> JSONView? {
        events.last { event in
            (try? event.member("type").string()) == type && (try? event.member("state_key").string()).map { $0.utf8.elementsEqual(key.utf8) } == true
        }
    }
}

/// One `room_invite` row.
struct InviteRow: Sendable, SQLRowDecodable {
    /// The stripped state's bytes.
    let stripped: [UInt8]
    /// The inviter, when the stripped state names one.
    let inviter: UserNid?

    /// Decodes `stripped, inviter_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        stripped = try row.blob(0)
        inviter = try row.optionalInt64(1).map { value throws(StoreFailure) in
            do {
                return try UserNid(value)
            } catch {
                throw row.failure(1, .outOfRange)
            }
        }
    }
}

/// Reads a room's invite.
enum InviteRowQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = InviteRow

    /// The SQL.
    var sql: StaticString { "SELECT stripped, inviter_nid FROM room_invite WHERE room_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per invited room in a sync segment.
    var heat: StatementHeat { .hot }
}
