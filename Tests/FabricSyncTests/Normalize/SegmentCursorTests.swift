import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// The normaliser's pass 2 (backbone 2.1, 2.2; DC 6.4): units in application order within `SegmentBudget`, the head
/// first whatever the byte order, oversized rooms in state parts with their non-member state first, and only the
/// last unit final. Weaker oracle: the expected units follow the budget rules of backbone 2.1 written into each
/// test; the engine's integration tests apply the same units to tuwunel's responses.
struct SegmentCursorTests {
    /// tuwunel writes `rooms` before `to_device` and `account_data`; 150 to-device events still come first, as a head
    /// unit of 100 and a last head portion of 50 that shares the room unit, and only the last unit is final. A head
    /// segment holds at most 100 to-device events because each Olm decryption of a room key costs the agent about
    /// 0.15 ms, so 500 of them took 75 ms and up to 240 ms on a busy machine (BB-A22).
    @Test func headPortionsPrecedeRoomsWrittenBeforeThem() throws {
        // Arrange
        let room = RoomEntry(group: "join", id: "!a:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m1")]))
        let body = SyncBodies.response(rooms: [room], toDevice: (0..<150).map(SyncBodies.toDevice), roomsFirst: true)

        // Act
        let units = try SyncBodies.units(body, frame: try SyncBodies.incremental())

        // Assert
        #expect(units.map(\.shape) == ["head:100", "rooms+head50:1!"])
        guard case .head(let first) = units[0].content else {
            Issue.record("the first unit is not a head unit")
            return
        }
        #expect(first.portion == .toDeviceOnly)
        #expect(first.responseToDeviceCount == 150)
        #expect(units.map(\.index) == [0, 1])
    }

    /// 250 small rooms make room units of at most 100 rooms; 50 rooms of 50 events make units of at most 100 events, the
    /// bound that keeps an agent's catch-up unit near 15 ms of work, a fifth of the 200 ms target, so it stays under
    /// the target on a busy machine (BB-A22: 2,000 events took 270 to 340 ms, and 250 events went over 200 ms under
    /// contention).
    @Test func roomUnitsStayWithinRoomAndEventBounds() throws {
        // Arrange
        let small = (0..<250).map { index in
            RoomEntry(group: "join", id: "!r\(index):example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$s\(index)")]))
        }
        let large = (0..<50).map { index in
            RoomEntry(
                group: "join", id: "!l\(index):example.org",
                value: SyncBodies.joined(stateAfter: [], timeline: (0..<50).map { SyncBodies.event("$l\(index)-\($0)") }))
        }

        // Act
        let byRooms = try SyncBodies.units(SyncBodies.response(rooms: small), frame: try SyncBodies.incremental())
        let byEvents = try SyncBodies.units(SyncBodies.response(rooms: large), frame: try SyncBodies.incremental())

        // Assert
        #expect(byRooms.map(\.shape) == ["rooms+head0:100", "rooms:100", "rooms:50!"])
        #expect(byEvents.map(\.shape) == ["rooms+head0:2"] + Array(repeating: "rooms:2", count: 23) + ["rooms:2!"])
        #expect(byEvents.flatMap(\.deltas).count == 50)
    }

    /// A room over the budget is split: its non-member state (create, encryption, name) in the first part, the other
    /// members in parts of at most 10 events (the reader's parts of the partitioned array, without the non-member and
    /// own events it read first) with other users' receipts in groups of 4, and a final part holding the own member
    /// event, the timeline and the own receipt; no part carries the own member event or a timeline event.
    @Test func oversizedRoomSplitsNonMemberStateFirstAndOwnMemberLast() throws {
        // Arrange
        let others = (0..<34).map { SyncBodies.member("@u\($0):example.org", id: "$u\($0)") }
        let state =
            Array(others.prefix(17)) + [
                SyncBodies.create(), SyncBodies.event("$enc", type: "m.room.encryption", stateKey: "", content: ["algorithm": "m.megolm.v1.aes-sha2"]),
                SyncBodies.member(SyncBodies.me, id: "$me"), SyncBodies.event("$name", type: "m.room.name", stateKey: "", content: ["name": "Big"]),
            ] + Array(others.dropFirst(17))
        let receipts = (0..<9).map { ReceiptMark(event: "$t1", user: "@u\($0):example.org", ts: 5) } + [ReceiptMark(event: "$t2", user: SyncBodies.me, ts: 6)]
        let room = RoomEntry(
            group: "join", id: "!big:example.org",
            value: SyncBodies.joined(stateAfter: state, timeline: [SyncBodies.event("$t1"), SyncBodies.event("$t2")], receipts: receipts))

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: [room]), frame: try SyncBodies.incremental(budget: try SyncBodies.smallParts()))

        // Assert
        let parts = units.compactMap { unit -> RoomStatePart? in
            guard case .statePart(let part) = unit.content else {
                return nil
            }
            return part.part
        }
        let partEvents = parts.map { part -> [String] in
            guard case .roomState(let events) = part.events else {
                return []
            }
            return events.ids
        }
        #expect(units.map(\.shape) == ["head:0", "part:0", "part:1", "part:2", "part:3", "part:4", "rooms:1!"])
        #expect(partEvents.first == ["$create", "$enc", "$name"])
        #expect(partEvents.dropFirst().map(\.count) == [10, 7, 9, 8])
        #expect(Set(partEvents.dropFirst().flatMap(\.self)) == Set((0..<34).map { "$u\($0)" }))
        #expect(parts.map(\.othersReceipts.count) == [4, 4, 1, 0, 0])
        let final = try #require(units.last?.deltas.first)
        #expect(final.state.block.events.ids == ["$me"])
        #expect(final.timeline.events.ids == ["$t1", "$t2"])
        #expect(final.receipts.count == 1)
    }

    /// Under the standard budget a room of 1,200 other members is applied in state parts of at most 500 events: its
    /// create event alone, then the reader's parts of the state array without the events read first (499, 500 and
    /// 201 members), and a final part. A part of 2,000 members took 60 to 110 ms of work and up to 330 ms in the app's
    /// bootstrap on a busy machine (BB-A22); 500 keep a part near a fifth of the 200 ms target.
    @Test func standardSegmentLimitsSplitLargeRoomIntoPartsOfAtMost500Events() throws {
        // Arrange
        let state = [SyncBodies.create()] + (0..<1_200).map { SyncBodies.member("@u\($0):example.org", id: "$u\($0)") } + [SyncBodies.member(SyncBodies.me, id: "$me")]
        let room = RoomEntry(group: "join", id: "!large:example.org", value: SyncBodies.joined(stateAfter: state, timeline: [SyncBodies.event("$t1")]))

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: [room]), frame: try SyncBodies.incremental())

        // Assert
        let partEvents = units.compactMap { unit -> [String]? in
            guard case .statePart(let part) = unit.content, case .roomState(let events) = part.part.events else {
                return nil
            }
            return events.ids
        }
        #expect(units.map(\.shape) == ["head:0", "part:0", "part:1", "part:2", "part:3", "rooms:1!"])
        #expect(partEvents.map(\.count) == [1, 499, 500, 201])
        #expect(Set(partEvents.dropFirst().flatMap(\.self)) == Set((0..<1_200).map { "$u\($0)" }))
        #expect(units.last?.deltas.first?.state.block.events.ids == ["$me"])
    }

    /// An incremental join whose block carries the room's create event is complete (D24): every part and the final
    /// part apply it with complete scope, which only the normaliser, reading the whole block, can decide.
    @Test func incrementalJoinCarryingCreateIsCompleteInEveryPart() throws {
        // Arrange
        let state = [SyncBodies.create()] + (0..<25).map { SyncBodies.member("@u\($0):example.org", id: "$u\($0)") } + [SyncBodies.member(SyncBodies.me, id: "$me")]
        let room = RoomEntry(group: "join", id: "!join:example.org", value: SyncBodies.joined(stateAfter: state, timeline: []))

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: [room]), frame: try SyncBodies.incremental(budget: try SyncBodies.smallParts()))

        // Assert
        let complete = SnapshotScope.complete(types: StateTypeSelection(types: .all, members: .complete))
        let scopes = units.compactMap { unit -> SnapshotScope? in
            guard case .statePart(let part) = unit.content else {
                return nil
            }
            return part.scope
        }
        #expect(scopes.count == 4)
        #expect(scopes.allSatisfy { $0 == complete })
        #expect(units.last?.deltas.first?.state.scope == complete)
    }

    /// A room in both `leave` and `join` resolves to `join`, and the leave section's timeline is ingested first; an
    /// event repeated within the timeline keeps its first position.
    @Test func joinWinsOverLeaveWhoseTimelineComesFirstAndRepeatsCollapse() throws {
        // Arrange
        let left = RoomEntry(group: "leave", id: "!both:example.org", value: SyncBodies.left(timeline: [SyncBodies.event("$old1"), SyncBodies.event("$old2")]))
        let joined = RoomEntry(
            group: "join", id: "!both:example.org",
            value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$new1"), SyncBodies.event("$old2"), SyncBodies.event("$new1")]))

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: [left, joined]), frame: try SyncBodies.incremental())

        // Assert
        let delta = try #require(units.last?.deltas.first)
        #expect(delta.section == .join)
        #expect(delta.timeline.events.ids == ["$old1", "$old2", "$new1"])
        #expect(units.flatMap(\.deltas).count == 1)
    }

    /// Receipts are coalesced to the latest per (user, type, thread); typing is reported apart and never in the delta.
    @Test func receiptsCoalesceToLatestPerKeyAndTypingStaysApart() throws {
        // Arrange
        let receipts = [
            ReceiptMark(event: "$a", user: SyncBodies.alice, ts: 1), ReceiptMark(event: "$b", user: SyncBodies.alice, ts: 2),
            ReceiptMark(event: "$a", user: SyncBodies.me, ts: 3),
        ]
        let room = RoomEntry(
            group: "join", id: "!r:example.org",
            value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$a"), SyncBodies.event("$b")], receipts: receipts, typing: [SyncBodies.alice]))
        let body = SyncBodies.response(rooms: [room])
        let reader = try JSONStreamReader(body: .memory(body), layout: .syncResponse)
        var cursor = try SegmentCursor(reader: reader, frame: try SyncBodies.incremental(), head: .apply(.memory(body)))

        // Act
        let unit = try #require(try cursor.next())

        // Assert
        let entries = unit.deltas.first?.receipts.compactMap { decoded -> String? in
            guard case .valid(let entry, _) = decoded else {
                return nil
            }
            return "\(entry.user.rawValue)->\(entry.event.rawValue)"
        }
        #expect(entries?.sorted() == ["@alice:example.org->$b", "@me:example.org->$a"])
        #expect(cursor.typing[try RoomId("!r:example.org")] == [try UserId(SyncBodies.alice)])
    }

    /// The skeleton applies rooms most active first by the latest event's timestamp clamped to the response's receipt
    /// time, then by room ID, so a forged future timestamp ranks no higher than the receipt instant.
    @Test func skeletonRoomsFollowClampedActivityRank() throws {
        // Arrange
        let rooms = [
            RoomEntry(group: "join", id: "!old:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$o", ts: 100)])),
            RoomEntry(group: "join", id: "!future:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$f", ts: 99_999)])),
            RoomEntry(group: "join", id: "!recent:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$r", ts: 5_000)])),
            RoomEntry(group: "join", id: "!atreceipt:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$a", ts: 5_000)])),
        ]

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: rooms), frame: try SyncBodies.skeleton(receivedAt: 5_000))

        // Assert
        #expect(units.flatMap(\.deltas).map(\.room.rawValue) == ["!atreceipt:example.org", "!future:example.org", "!recent:example.org", "!old:example.org"])
    }

    /// A bootstrap chunk ignores its head; a chunk with no room still closes with one empty final unit.
    @Test func bootstrapChunkDiscardsHeadAndAlwaysClosesWithAFinalUnit() throws {
        // Arrange
        let room = RoomEntry(group: "join", id: "!a:example.org", value: SyncBodies.joined(stateAfter: [], timeline: []))
        let withRoom = SyncBodies.response(rooms: [room], toDevice: [SyncBodies.toDevice(1)])
        let empty = SyncBodies.response(rooms: [], toDevice: [SyncBodies.toDevice(1)])

        // Act
        let roomUnits = try SyncBodies.units(withRoom, frame: try SyncBodies.incremental(), head: .discard)
        let emptyUnits = try SyncBodies.units(empty, frame: try SyncBodies.incremental(), head: .discard)

        // Assert
        #expect(roomUnits.map(\.shape) == ["rooms:1!"])
        #expect(emptyUnits.map(\.shape) == ["rooms:0!"])
    }

    /// A room whose `timeline` is not an object is a malformed room, kept for quarantine, and the response's other
    /// rooms are normalised as usual.
    @Test func structurallyDefectiveRoomIsKeptAsMalformed() throws {
        // Arrange
        let broken = RoomEntry(group: "join", id: "!broken:example.org", value: ["timeline": "not an object"])
        let fine = RoomEntry(group: "join", id: "!fine:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$ok")]))

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: [broken, fine]), frame: try SyncBodies.incremental())

        // Assert
        guard case .rooms(_, let rooms) = try #require(units.first).content else {
            Issue.record("not a room unit")
            return
        }
        #expect(rooms.map(\.room.rawValue) == ["!broken:example.org", "!fine:example.org"])
        guard case .malformed(let malformed) = rooms[0] else {
            Issue.record("the defective room was not kept as malformed")
            return
        }
        #expect(malformed.group == .join)
        #expect(units.flatMap(\.deltas).first?.timeline.events.ids == ["$ok"])
    }

    /// A room section past its budget's bound outside its partitioned state (hostile-input audit A11; 32 MiB in
    /// production, `SegmentBudget.sectionBytes`) is quarantined unread, as a defective one is, so one room's timeline is
    /// never parsed whole at any size; a section of exactly the bound reads, and the response's other rooms are
    /// normalised as usual.
    @Test func roomSectionPastItsBoundIsQuarantinedUnread() throws {
        // Arrange
        let at = SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$near", content: ["body": .string(String(repeating: "x", count: 4_000))])])
        let past = SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$past", content: ["body": .string(String(repeating: "x", count: 4_001))])])
        let standard = SegmentBudget.standard
        let budget = try SegmentBudget(
            toDeviceEvents: standard.toDeviceEvents, rooms: standard.rooms, events: standard.events, bytes: standard.bytes,
            partEvents: standard.partEvents, partBytes: standard.partBytes, receiptGroup: standard.receiptGroup,
            sectionBytes: at.encoded().count)
        let rooms = [RoomEntry(group: "join", id: "!large:example.org", value: past), RoomEntry(group: "join", id: "!under:example.org", value: at)]

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: rooms), frame: try SyncBodies.incremental(budget: budget))

        // Assert
        let read = units.flatMap { unit -> [UnitRoom] in
            guard case .rooms(_, let rooms) = unit.content else {
                return []
            }
            return rooms
        }
        let quarantined = read.compactMap { room -> MalformedRoom? in
            guard case .malformed(let malformed) = room else {
                return nil
            }
            return malformed
        }
        #expect(past.encoded().count == budget.sectionBytes + 1)
        #expect(quarantined.map(\.room.rawValue) == ["!large:example.org"])
        #expect(quarantined.map(\.error) == [JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.roomSectionTooLarge")))])
        #expect(units.flatMap(\.deltas).map(\.room.rawValue) == ["!under:example.org"])
    }

    /// A body without `next_batch` is not a sync response.
    @Test func responseWithoutNextBatchIsRefused() throws {
        // Arrange
        let body = JSONValue.object(JSONObject(members: [JSONObject.Member(key: "rooms", value: [:])])).encoded()
        let reader = try JSONStreamReader(body: .memory(body), layout: .syncResponse)

        // Act
        let outcome = Result { () throws(NormalizeError) -> SegmentCursor in try SegmentCursor(reader: reader, frame: try! SyncBodies.incremental(), head: .apply(.memory(body))) }

        // Assert
        guard case .failure(let failure) = outcome else {
            Issue.record("a response without next_batch was accepted")
            return
        }
        #expect(failure == .head(.missingNextBatch))
    }
}
