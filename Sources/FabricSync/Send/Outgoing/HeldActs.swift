package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricWork

/// The room and setting acts of the person that waited an hour without a connection and are held for them
/// (`ParkReason.noConnection`, audit row 14, DESIGN 3.12.3): a join, leave, invitation, removal, ban, room setting or
/// room picture made offline is never done by itself. The conversation it was made in shows each as a line, "Not done.
/// There was no connection for over an hour.", with Try Again and Drop.
///
/// Only acts that belong to a conversation are read: an act's room comes from its lane (the room's lane, or a room's
/// state document) or from its payload (a room administration action, a room setting, whose change of encryption runs
/// on no lane). A room created offline has no conversation yet.
///
/// ```swift
/// let acts = try HeldActs.inRoom(room, account: me, in: snapshot)
/// ```
package enum HeldActs {
    /// The held acts of `room`, oldest first.
    package static func inRoom(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [HeldAct] {
        var acts: [HeldAct] = []
        for row in try snapshot.query(HeldActQuery.all, NoBindings()) {
            guard let id = try? IntentID(bytes: row.intent), case .found(let header) = try IntentRecords.header(of: id, in: snapshot),
                OutgoingHeld.isHeld(header), let read = try act(of: header, in: snapshot), read.room == room
            else {
                continue
            }
            let nothingLeft = try IntentRecords.nothingLeft(id, in: snapshot)
            let reach: HeldActReach = header.attempts == 0 || nothingLeft ? .nothingLeft : .mayHaveLeft
            let position: Int64? = if case .serial(_, let position) = header.lane { position } else { nil }
            acts.append(
                HeldAct(
                    intent: id, act: read.act, standing: try standing(of: read.act, in: room, snapshot: snapshot), reach: reach,
                    lanePosition: position, writtenInOlderVersion: try IntentRecords.writtenInOlderVersion(id, in: snapshot)))
        }
        for row in try snapshot.query(WaitingActQuery.all, NoBindings()) {
            guard let id = try? IntentID(bytes: row.intent), let blocker = row.blocker,
                case .found(let header) = try IntentRecords.header(of: id, in: snapshot), let read = try act(of: header, in: snapshot), read.room == room
            else {
                continue
            }
            let position: Int64? = if case .serial(_, let position) = header.lane { position } else { nil }
            let ahead: HeldAhead = blocker == SendRoomEventKind.id.rawValue || blocker == RedactKind.id.rawValue ? .message : .act
            acts.append(
                HeldAct(
                    intent: id, act: read.act, standing: try standing(of: read.act, in: room, snapshot: snapshot), reach: .nothingLeft,
                    lanePosition: position, wait: .behind(ahead)))
        }
        return acts
    }

    /// The room and act of a held intent of a kind this read knows; nil for any other.
    private static func act(of header: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> (room: RoomId, act: HeldActKind)? {
        let key: LaneKey? =
            switch header.lane {
            case .serial(let text, _): try? LaneKey(encoded: text)
            case .independent: nil
            }
        switch header.kind {
        case MembershipKind.id:
            guard case .found(let payload) = try IntentRecords.payload(of: header.id, as: MembershipKind.self, in: snapshot) else {
                return nil
            }
            let act: HeldActKind =
                switch payload.action {
                case .join: .join
                case .knock: .knock
                case .leave: .leave
                case .forget: .forget
                case .invite(let user): .invite(user)
                case .kick(let user): .remove(user)
                case .ban(let user): .ban(user)
                case .unban(let user): .unban(user)
                }
            return (payload.room, act)
        case SetStateKind.id:
            // The room is the change's own: turning encryption on runs on no lane (`SetStateKind.lane(for:)`).
            guard case .found(let payload) = try IntentRecords.payload(of: header.id, as: SetStateKind.self, in: snapshot) else {
                return nil
            }
            return (payload.command.room, .setting(payload.command.eventType))
        case SetRoomPhotoKind.id:
            guard case .room(let room)? = key else {
                return nil
            }
            return (room, .picture)
        case UserDocuments.kindID:
            guard case .sharedDocument(.state(let room, let type, _))? = key else {
                return nil
            }
            return (room, .setting(type))
        case RoomAdminKind.id:
            guard case .found(let payload) = try IntentRecords.payload(of: header.id, as: RoomAdminKind.self, in: snapshot),
                let room = payload.command.action.room
            else {
                return nil
            }
            return (room, .administration)
        default:
            return nil
        }
    }

    /// Whether `act` can still be done in `room`: every act but a join or a knock needs the account in the room, and a
    /// join answers an invitation only while the invitation stands or the room lets anyone join (which only the server
    /// knows, so a join is never refused here unless the account was banned).
    private static func standing(of act: HeldActKind, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> HeldActStanding {
        guard case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
            return .stillPossible
        }
        switch act {
        case .join, .knock:
            return meta.ownMembership == .banned ? .noLongerPossible : .stillPossible
        case .leave, .forget:
            return .stillPossible
        case .invite, .remove, .ban, .unban, .setting, .picture, .administration:
            return meta.ownMembership == .joined ? .stillPossible : .noLongerPossible
        }
    }
}

/// One held act, as its conversation's line shows it.
package struct HeldAct: Sendable, Hashable {
    /// Its intent, which Try Again reopens and Drop removes.
    package let intent: IntentID
    /// What the person did.
    package let act: HeldActKind
    /// Whether it can still be done.
    package let standing: HeldActStanding
    /// Whether a request of it may already have reached the server.
    package let reach: HeldActReach
    /// Its position in its serial lane, nil on an independent lane: the room's later sends wait behind one on the room's
    /// lane.
    package let lanePosition: Int64?
    /// Whether it is held, or still waiting behind something of its room's queue that was not sent or done.
    package let wait: HeldActWait
    /// Whether an older or another build wrote it (U-A-1): held, it says so instead of the hour without a connection.
    package let writtenInOlderVersion: Bool

    /// A held act from its parts.
    package init(
        intent: IntentID, act: HeldActKind, standing: HeldActStanding, reach: HeldActReach, lanePosition: Int64? = nil, wait: HeldActWait = .held,
        writtenInOlderVersion: Bool = false
    ) {
        self.intent = intent
        self.act = act
        self.standing = standing
        self.reach = reach
        self.lanePosition = lanePosition
        self.wait = wait
        self.writtenInOlderVersion = writtenInOlderVersion
    }

    /// The transaction its row in the conversation is known by: made from its intent, never sent.
    package var rowTransaction: TransactionId {
        // An intent ID is sixteen bytes, so its hex text is a valid transaction ID.
        (try? TransactionId("held-act-" + intent.bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())) ?? TransactionId.generate()
    }
}

/// What a held act does.
package enum HeldActKind: Sendable, Hashable {
    /// Join the conversation.
    case join
    /// Ask to join it.
    case knock
    /// Leave it.
    case leave
    /// Forget it.
    case forget
    /// Invite this person.
    case invite(UserId)
    /// Remove this person.
    case remove(UserId)
    /// Ban this person.
    case ban(UserId)
    /// Let this person back.
    case unban(UserId)
    /// Change the conversation's state of this type (its name, topic, who may do what, its pins).
    case setting(EventType)
    /// Change its picture.
    case picture
    /// An administration act: an address, the directory, an upgrade, an email invitation, a report.
    case administration
}

/// Why a room act shows in its conversation.
package enum HeldActWait: Sendable, Hashable {
    /// It waited an hour without a connection and is held until the person answers.
    case held
    /// It is still waiting, behind a message (or reaction, edit or deletion) of its room that was not sent, or a room act
    /// that was not done: the room's queue keeps its order, so it goes only once that one is sent, done or deleted, and
    /// nothing else says it waits.
    case behind(HeldAhead)
}

/// Whether a held act can still be done.
package enum HeldActStanding: Sendable, Hashable {
    /// It can: Try Again sends it.
    case stillPossible
    /// Its time passed for another reason (the account left or was removed, or is banned from the room): it is never
    /// tried again, only dropped.
    case noLongerPossible
}

/// Whether a request of a held act may already have reached the server.
package enum HeldActReach: Sendable, Hashable {
    /// No request of it left this Mac: it was not done.
    case nothingLeft
    /// One may have: it may have been done.
    case mayHaveLeft
}

extension RoomAdminAction {
    /// The room the action is about, nil for a report about a person.
    var room: RoomId? {
        switch self {
        case .publishAlias(_, let room), .removeAlias(_, let room): room
        case .setDirectoryVisibility(let room, _), .reportEvent(let room, _, _), .reportRoom(let room, _), .upgradeRoom(let room, _, _),
            .inviteByThirdParty(let room, _):
            room
        case .reportUser: nil
        }
    }
}

/// The held intents of the person's room and setting kinds (`state` 3 parked, `noConnection`), oldest first.
enum HeldActQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID.
    typealias Row = HeldActRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent_id FROM intent
        WHERE state = 3 AND park_reason = '["noConnection"]'
          AND kind IN ('sync.membership', 'sync.setState', 'sync.setRoomPhoto', 'sync.sharedDocumentEdit', 'sync.roomAdmin')
        ORDER BY created_commit
        """
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The pending room acts on a serial lane with something ahead of them that was not sent or done (parked or failed), each
/// with the kind of the first such one, oldest first.
enum WaitingActQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID and the kind ahead.
    typealias Row = WaitingActRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent_id, blocker FROM (
          SELECT a.intent_id, a.created_commit,
            (SELECT h.kind FROM intent h
             WHERE h.lane = a.lane AND h.lane_seq < a.lane_seq AND h.state IN (3, 5)
             ORDER BY h.lane_seq LIMIT 1) AS blocker
          FROM intent a
          WHERE a.state = 1 AND a.lane IS NOT NULL
            AND a.kind IN ('sync.membership', 'sync.setState', 'sync.setRoomPhoto', 'sync.sharedDocumentEdit', 'sync.roomAdmin')
        )
        WHERE blocker IS NOT NULL
        ORDER BY created_commit
        """
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// A waiting act's intent ID and the kind of what holds its lane.
struct WaitingActRow: Sendable, SQLRowDecodable {
    /// Its bytes.
    let intent: [UInt8]
    /// The kind ahead of it, `sync.sendRoomEvent` for a message.
    let blocker: String?

    /// Decodes columns 0 and 1.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        intent = try row.blob(0)
        blocker = try row.optionalText(1)
    }
}

/// One intent ID.
struct HeldActRow: Sendable, SQLRowDecodable {
    /// Its bytes.
    let intent: [UInt8]

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        intent = try row.blob(0)
    }
}
