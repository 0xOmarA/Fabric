internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// The rooms of a response, each with every membership section it appeared in, in application order (DC 6.4
/// "Section precedence", 6.5 "Activity order at bootstrap").
///
/// Pass 1 already indexed every room member, so grouping a room's sections reads only the index; the room views
/// themselves are read one room at a time when the room is normalised.
struct RoomCatalogue {
    /// The rooms in application order, each with its indexed members by section.
    let rooms: [CataloguedRoom]

    /// The catalogue of `reader`'s members in `ordering`.
    static func of(_ reader: JSONStreamReader, ordering: RoomOrdering) -> RoomCatalogue {
        var order: [JSONKey] = []
        var members: [JSONKey: [IndexedMember]] = [:]
        for member in reader.members {
            if members[member.key] == nil {
                order.append(member.key)
            }
            members[member.key, default: []].append(member)
        }
        let rooms = order.map { CataloguedRoom(key: $0, members: members[$0] ?? []) }
        switch ordering {
        case .received:
            return RoomCatalogue(rooms: rooms)
        case .activityRank(let receivedAt):
            return RoomCatalogue(rooms: ActivityRank.sorted(rooms, reader: reader, receivedAt: receivedAt))
        case .chosen(let chosen):
            let byRoom = Dictionary(rooms.map { ($0.key.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
            return RoomCatalogue(rooms: chosen.compactMap { byRoom[$0.rawValue] })
        }
    }
}

/// One room of the catalogue.
struct CataloguedRoom {
    /// The member key: the room ID as the server wrote it.
    let key: JSONKey
    /// The room's members, one per section it appeared in, in byte order.
    let members: [IndexedMember]
}

/// A room's sections read as views, with precedence decided.
enum RoomSectionsReading {
    /// The room reads: the winning section, and the left section whose timeline is ingested first.
    case readable(RoomSections)
    /// A section of the room is structurally defective.
    case malformed(MalformedRoom)
    /// Every section of the room belongs to a group this spec version does not define: nothing to apply.
    case unknown
}

/// A readable room's sections.
struct RoomSections {
    /// The room.
    let room: RoomId
    /// The section that won (DC 6.4 "Section precedence").
    let winner: RoomSectionView
    /// The indexed member of the winning section, for its partitioned arrays.
    let winnerMember: IndexedMember
    /// The `leave` section when another section won: its timeline is ingested before the winner's.
    let precedingLeave: LeftRoomView?
    /// The bytes of every section, joined.
    let raw: RawJSON

    /// The bytes of `member` that are parsed whole: its value without the arrays read in parts.
    static func parsedBytes(of member: IndexedMember) -> Int {
        member.range.count - member.partitions.reduce(0) { $0 + $1.range.count }
    }

    /// Reads `room`'s sections from `reader`; a section past `sectionBytes` outside its partitioned arrays
    /// (`SegmentBudget.sectionBytes`) is quarantined unread.
    static func read(
        _ room: CataloguedRoom, reader: JSONStreamReader, limit: TimelineLimit, sectionBytes: Int
    ) throws(JSONStreamError) -> RoomSectionsReading {
        var views: [ReadSection] = []
        var bytes: [UInt8] = []
        for member in room.members {
            guard Self.parsedBytes(of: member) <= sectionBytes else {
                guard let id = try? RoomId(room.key.rawValue), let group = MembershipGroup.named(member.group) else {
                    return .unknown
                }
                let tooLarge = JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.roomSectionTooLarge")))
                return .malformed(MalformedRoom(room: id, group: group, raw: RawJSON(bytes: Array("{}".utf8)), error: tooLarge, limit: limit))
            }
            let view = try reader.view(of: member)
            bytes += view.raw.bytes
            switch SyncSectionView(.member(member, view)) {
            case .room(let section):
                views.append(ReadSection(member: member, view: section))
            case .malformed(_, let raw, let error):
                guard let id = try? RoomId(room.key.rawValue), let group = MembershipGroup.named(member.group) else {
                    return .unknown
                }
                return .malformed(MalformedRoom(room: id, group: group, raw: raw, error: error, limit: limit))
            case .unknown, .nextBatch, .accountData, .presence, .toDevice, .deviceLists, .oneTimeKeyCounts, .unusedFallbackKeyTypes:
                continue
            }
        }
        guard let winning = views.min(by: { $0.view.membership.precedence < $1.view.membership.precedence }) else {
            return .unknown
        }
        let leave = views.lazy.compactMap { section -> LeftRoomView? in
            guard case .left(let left) = section.view.body else {
                return nil
            }
            return left
        }.first
        let precedingLeave: LeftRoomView? =
            switch winning.view.membership {
            case .leave: nil
            case .join, .invite, .knock: leave
            }
        return .readable(
            RoomSections(
                room: winning.view.room, winner: winning.view, winnerMember: winning.member, precedingLeave: precedingLeave,
                raw: RawJSON(bytes: bytes)))
    }
}

/// One section of a room with its indexed member.
private struct ReadSection {
    /// The indexed member.
    let member: IndexedMember
    /// The section's view.
    let view: RoomSectionView
}

/// Precedence of membership sections (DC 6.4): `join` wins over `invite` and `knock`, every active section wins
/// over `leave` (a server only emits an active section for the current membership, synapse#14683).
extension MembershipGroup {
    /// Lower wins.
    var precedence: Int {
        switch self {
        case .join: 0
        case .invite: 1
        case .knock: 2
        case .leave: 3
        }
    }

    /// The group whose key under `rooms` is `key`.
    static func named(_ key: JSONKey) -> MembershipGroup? {
        allCases.first { group in
            switch group {
            case .join: key == "join"
            case .invite: key == "invite"
            case .knock: key == "knock"
            case .leave: key == "leave"
            }
        }
    }
}

/// The skeleton's activity order (DC 6.5): latest event's `origin_server_ts`, clamped to the response's receipt
/// time on the homeserver's clock, newest first, then room ID.
enum ActivityRank {
    /// `rooms` sorted most active first.
    static func sorted(_ rooms: [CataloguedRoom], reader: JSONStreamReader, receivedAt: Knowledge<ServerInstant>) -> [CataloguedRoom] {
        let ranked = rooms.map { room in RankedRoom(room: room, timestamp: latestTimestamp(of: room, reader: reader, receivedAt: receivedAt)) }
        return ranked.sorted { left, right in
            left.timestamp != right.timestamp ? left.timestamp > right.timestamp : left.room.key.rawValue.utf8.lexicographicallyPrecedes(right.room.key.rawValue.utf8)
        }.map(\.room)
    }

    /// The clamped timestamp of a room's latest timeline event; 0 for a room without a readable one, so it ranks
    /// after every room with activity.
    private static func latestTimestamp(of room: CataloguedRoom, reader: JSONStreamReader, receivedAt: Knowledge<ServerInstant>) -> Int64 {
        let latest = room.members.compactMap { member -> Int64? in
            guard let view = try? reader.view(of: member), let events = try? view["timeline"]?.member("events").elements() else {
                return nil
            }
            return events.compactMap { (try? $0.decode(Int64.self, at: "origin_server_ts")).map(WireNumber.pinnedInstant)?.milliseconds }.max()
        }.max() ?? 0
        let clamped = max(latest, 0)
        switch receivedAt {
        case .known(let instant): return min(clamped, instant.milliseconds)
        case .confirmedAbsent, .unknown, .unavailable: return clamped
        }
    }
}

/// A catalogued room with its rank.
private struct RankedRoom {
    /// The room.
    let room: CataloguedRoom
    /// Its clamped latest timestamp.
    let timestamp: Int64
}
