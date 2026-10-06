package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Pass 2 of one sync response: its units in application order, one transaction each (backbone 2.1, 2.2; DC 6.4).
///
/// The head comes first, whatever its position in the bytes: to-device events in portions of at most 500, the last
/// portion with the key metadata and the account data. Then rooms, whole, up to 100 rooms, 2,000 events or 2 MiB per
/// unit; a room that exceeds the budget on its own is split by `StatePartEmitter`, its state parts each their own
/// unit before the unit holding its final part. The last head portion shares the first room unit when both fit one
/// budget, so a typical incremental response is one transaction. The cursor looks one unit ahead, so the last unit
/// it yields is the only one marked `final`, the one that advances the position (Law 1).
///
/// Memory is bounded by one unit: the reader materialises one room view (partitioned state arrays read as `[]`) or
/// one part of a partitioned array at a time, and only the non-member state of an oversized room is held across
/// its parts. A cursor is single-use and not `Sendable`; the engine drives it on its own executor between
/// transactions.
///
/// ```swift
/// var cursor = try SegmentCursor(reader: reader, frame: frame, head: .apply)
/// while let unit = try cursor.next() { ... }
/// ```
package struct SegmentCursor {
    /// The response's head sections.
    package let head: ResponseHead
    /// The indexed body.
    private let reader: JSONStreamReader
    /// The request the response answers.
    private let frame: ResponseFrame
    /// Head portions not yet emitted.
    private var headUnits: [HeadUnit]
    /// Whether the cursor must close with a unit even when it has nothing to apply.
    private let handling: HeadHandling
    /// The rooms in application order.
    private let catalogue: RoomCatalogue
    /// The next room of the catalogue.
    private var nextRoom = 0
    /// The oversized room being split.
    private var emitter: StatePartEmitter?
    /// One room item read ahead.
    private var pendingItem: RoomItem?
    /// One unit read ahead, so the last one is known.
    private var lookahead = Lookahead.notStarted
    /// The index of the next unit.
    private var nextIndex = 0
    /// Whether any room unit was produced (a discarding cursor closes with an empty one otherwise).
    private var producedRooms = false
    /// The typing reports read so far, by room.
    package private(set) var typing: [RoomId: [UserId]] = [:]
    /// Receipt entries skipped because they did not decode.
    package private(set) var skippedReceipts = 0

    /// A cursor over `reader`'s body, answering the request of `frame`.
    package init(reader: JSONStreamReader, frame: ResponseFrame, head handling: HeadHandling) throws(NormalizeError) {
        do {
            head = try ResponseHead.read(reader)
        } catch {
            throw .head(error)
        }
        self.reader = reader
        self.frame = frame
        self.handling = handling
        switch handling {
        case .apply: headUnits = head.units(budget: frame.budget)
        case .discard: headUnits = []
        }
        catalogue = RoomCatalogue.of(reader, ordering: frame.ordering)
    }

    /// Whether the response carries nothing to apply besides its position: no head content and no room.
    package var isEmptyResponse: Bool {
        head.isEmpty && catalogue.rooms.isEmpty
    }

    /// Every room the response names, whatever its section.
    package var presentRooms: Set<RoomId> {
        Set(catalogue.rooms.compactMap { try? RoomId($0.key.rawValue) })
    }

    /// The next unit, or `nil` after the last.
    package mutating func next() throws(NormalizeError) -> SyncUnit? {
        let current: SyncUnitContent
        switch lookahead {
        case .exhausted:
            return nil
        case .notStarted:
            guard let first = try produce() else {
                lookahead = .exhausted
                return nil
            }
            current = first
        case .holding(let held):
            current = held
        }
        let following = try produce()
        lookahead = following.map(Lookahead.holding) ?? .exhausted
        defer { nextIndex += 1 }
        return SyncUnit(index: nextIndex, finality: following == nil ? .final : .intermediate, content: current)
    }

    /// The next unit's content in application order.
    private mutating func produce() throws(NormalizeError) -> SyncUnitContent? {
        if headUnits.count > 1 {
            return .head(headUnits.removeFirst())
        }
        let carried = headUnits.popLast()
        let budget = frame.budget
        var rooms: [UnitRoom] = []
        var events = carried?.segment.toDevice.count ?? 0
        var bytes = 0
        while let item = try peekItem() {
            switch item {
            case .part(let part):
                if !rooms.isEmpty {
                    return finishRooms(carried, rooms)
                }
                if let carried {
                    return .head(carried)
                }
                pendingItem = nil
                return .statePart(part)
            case .room(let room, let size):
                if !rooms.isEmpty, rooms.count >= budget.rooms || events + size.events > budget.events || bytes + size.bytes > budget.bytes {
                    return finishRooms(carried, rooms)
                }
                if rooms.isEmpty, let carried, events + size.events > budget.events {
                    return .head(carried)
                }
                pendingItem = nil
                rooms.append(room)
                events += size.events
                bytes += size.bytes
            }
        }
        if !rooms.isEmpty {
            return finishRooms(carried, rooms)
        }
        if let carried {
            return .head(carried)
        }
        switch handling {
        case .discard where !producedRooms:
            producedRooms = true
            return .rooms(nil, [])
        case .discard, .apply:
            return nil
        }
    }

    /// A room unit, recording that one was produced.
    private mutating func finishRooms(_ head: HeadUnit?, _ rooms: [UnitRoom]) -> SyncUnitContent {
        producedRooms = true
        return .rooms(head, rooms)
    }

    /// The next room item without consuming it.
    private mutating func peekItem() throws(NormalizeError) -> RoomItem? {
        if let pendingItem {
            return pendingItem
        }
        pendingItem = try generateItem()
        return pendingItem
    }

    /// Reads the next room item: a state part or final part of the room being split, or the next room.
    private mutating func generateItem() throws(NormalizeError) -> RoomItem? {
        while true {
            if var splitting = emitter {
                let output: PartOutput?
                do {
                    output = try splitting.next()
                } catch {
                    emitter = nil
                    return try Self.item(for: error, of: splitting.room)
                }
                switch output {
                case .part(let part):
                    emitter = splitting
                    return .part(part)
                case .final(let unit):
                    emitter = nil
                    return .room(.delta(unit), RoomSize(of: unit.delta))
                case .none:
                    emitter = nil
                    continue
                }
            }
            guard catalogue.rooms.indices.contains(nextRoom) else {
                return nil
            }
            let room = catalogue.rooms[nextRoom]
            nextRoom += 1
            if let item = try read(room) {
                return item
            }
        }
    }

    /// Reads one catalogued room: whole, malformed, or the start of a split.
    private mutating func read(_ room: CataloguedRoom) throws(NormalizeError) -> RoomItem? {
        let reading: RoomSectionsReading
        let material: RoomMaterial
        do {
            reading = try RoomSections.read(room, reader: reader, limit: frame.timelineLimit)
            guard case .readable(let sections) = reading else {
                return Self.item(for: reading)
            }
            material = try RoomMaterial.of(sections, frame: frame, reader: reader)
        } catch {
            throw .unreadable(error)
        }
        if case .typing(let users) = material.ephemeral.typing {
            typing[material.room] = users
        }
        skippedReceipts += material.ephemeral.skippedReceipts
        if material.fits(frame.budget), case .inline(let events) = material.state {
            let unit = RoomUnit(delta: material.wholeDelta(state: events), raw: material.raw, shape: .whole)
            return .room(.delta(unit), RoomSize(events: material.eventCount, bytes: material.byteCount))
        }
        do {
            emitter = try StatePartEmitter(material, frame: frame, reader: reader)
        } catch {
            return try Self.item(for: error, of: SplitRoom(room: material.room, group: material.group, raw: material.raw, limit: frame.timelineLimit))
        }
        return nil
    }

    /// The item of a room whose sections did not read as a room.
    private static func item(for reading: RoomSectionsReading) -> RoomItem? {
        switch reading {
        case .malformed(let room): .room(.malformed(room), RoomSize(events: 0, bytes: room.raw.bytes.count))
        case .unknown, .readable: nil
        }
    }

    /// The item of a room whose split failed: a body that cannot be read ends the response, a part that cannot be
    /// attributed makes the room malformed.
    private static func item(for error: StatePartError, of room: SplitRoom) throws(NormalizeError) -> RoomItem {
        switch error {
        case .unreadable(let failure):
            throw .unreadable(failure)
        case .unattributable:
            let malformed = MalformedRoom(
                room: room.room, group: room.group, raw: room.raw,
                error: JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.statePartUnattributable"))), limit: room.limit)
            return .room(.malformed(malformed), RoomSize(events: 0, bytes: room.raw.bytes.count))
        }
    }
}

/// Whether a response's head is applied.
package enum HeadHandling: Sendable, Equatable {
    /// The acknowledging stream: head sections are applied first.
    case apply
    /// A bootstrap chunk: its to-device, device-list and global account-data sections are ignored (D1), and the
    /// cursor still yields one closing unit when the response holds no room.
    case discard
}

/// Why a response could not be normalised.
package enum NormalizeError: Error, Sendable, Equatable {
    /// The head could not be read (no `next_batch`, or unreadable bytes).
    case head(ResponseHeadError)
    /// The body's bytes could not be read back: the spill file changed or vanished. The response is dropped and
    /// requested again (backbone 2.1: a missing spill file means "not fetched yet").
    case unreadable(JSONStreamError)
}

/// One unit read ahead.
private enum Lookahead {
    /// Nothing read yet.
    case notStarted
    /// The next unit's content.
    case holding(SyncUnitContent)
    /// The response is finished.
    case exhausted
}

/// One item of the room stream.
private enum RoomItem {
    /// A state part of an oversized room.
    case part(StatePartUnit)
    /// A whole room, a final part or a malformed room, with its size.
    case room(UnitRoom, RoomSize)
}

/// The events and bytes a room adds to a unit.
private struct RoomSize {
    /// Events.
    let events: Int
    /// Bytes.
    let bytes: Int

    /// A size from its parts.
    init(events: Int, bytes: Int) {
        self.events = events
        self.bytes = bytes
    }

    /// The size of a final part: its timeline, its state block and its receipts.
    init(of delta: RoomDelta) {
        let state = delta.state.block.events
        events = delta.timeline.events.count + state.count + delta.receipts.count
        bytes = (delta.timeline.events + state).reduce(0) { $0 + $1.raw.bytes.count }
    }
}

/// The identity of a room being split, for the malformed fallback.
private struct SplitRoom {
    /// The room.
    let room: RoomId
    /// Its winning section.
    let group: MembershipGroup
    /// Its bytes.
    let raw: RawJSON
    /// The request's timeline limit.
    let limit: TimelineLimit
}

/// The room a splitting emitter works on.
extension StatePartEmitter {
    /// The room's identity for the malformed fallback.
    fileprivate var room: SplitRoom {
        SplitRoom(room: roomId, group: group, raw: raw, limit: limit)
    }
}
