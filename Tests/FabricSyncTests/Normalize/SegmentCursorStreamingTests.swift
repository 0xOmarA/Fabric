import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Synchronization
import Testing

/// How the cursor reads a response lazily (backbone 2.1; DC 6.4; BB-A22): no unit is read ahead of the one being
/// yielded, the head's to-device events come from the parts of their array in server order, and a response whose
/// last rooms hold nothing to apply still ends with a final unit. Weaker oracle: the expected reads and units follow
/// the budget rules of backbone 2.1 written into each test.
struct SegmentCursorStreamingTests {
    /// 20 rooms of 50 events make units of 2 rooms; yielding the first unit reads the first 2 rooms and the third (the
    /// one that did not fit), never a room of the unit after it, so only one unit's rooms are in memory while it
    /// commits (BB-A22: a unit read ahead doubled the parse working set).
    @Test func firstUnitIsYieldedWithoutReadingTheRoomsOfTheNextUnit() throws {
        // Arrange
        let rooms = (0..<20).map { index in
            RoomEntry(
                group: "join", id: "!r\(index):example.org",
                value: SyncBodies.joined(stateAfter: [], timeline: (0..<50).map { SyncBodies.event("$r\(index)-\($0)") }))
        }
        let source = RecordingSource(bytes: SyncBodies.response(rooms: rooms))
        let reader = try JSONStreamReader(body: .source(source), layout: SegmentBudget.standard.streamLayout)
        var cursor = try SegmentCursor(reader: reader, frame: try SyncBodies.incremental(), head: .apply(.source(source)))
        source.forgetReads()

        // Act
        let unit = try #require(try cursor.next())

        // Assert
        #expect(unit.shape == "rooms+head0:2")
        #expect(source.furthestRead <= reader.members[2].range.upperBound)
        #expect(source.furthestRead > reader.members[1].range.upperBound)
    }

    /// With head segments of at most 10 to-device events, 25 events come as portions of 10, 10 and 5 in server order,
    /// each read as one part of the array; only the last carries the key metadata and account data (`complete`) and
    /// shares the room unit, and every portion knows the response's total.
    @Test func toDevicePortionsAreReadPartByPartInServerOrder() throws {
        // Arrange
        let room = RoomEntry(group: "join", id: "!a:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m1")]))
        let body = SyncBodies.response(rooms: [room], toDevice: (0..<25).map(SyncBodies.toDevice), roomsFirst: true)
        let budget = try SegmentBudget(toDeviceEvents: 10, rooms: 100, events: 250, bytes: 256 * 1_024, partEvents: 2_000, partBytes: 2 * 1_024 * 1_024, receiptGroup: 2_000)

        // Act
        let units = try SyncBodies.units(body, frame: try SyncBodies.incremental(budget: budget))

        // Assert
        let heads = units.compactMap(\.headUnit)
        #expect(units.map(\.shape) == ["head:10", "head:10", "rooms+head5:1!"])
        #expect(heads.map(\.portion) == [.toDeviceOnly, .toDeviceOnly, .complete])
        #expect(heads.allSatisfy { $0.responseToDeviceCount == 25 })
        #expect(heads.flatMap(\.toDeviceNumbers) == Array(0..<25))
    }

    /// A head segment is one part of the array, so it also stops at the part byte bound: with parts of 200 bytes, six
    /// to-device events of about 80 bytes come two at a time (under the standard bound, 512 KiB of events at most).
    @Test func toDevicePortionsStopAtThePartByteBound() throws {
        // Arrange
        let body = SyncBodies.response(rooms: [], toDevice: (0..<6).map(SyncBodies.toDevice))
        let budget = try SegmentBudget(toDeviceEvents: 500, rooms: 100, events: 250, bytes: 256 * 1_024, partEvents: 2_000, partBytes: 200, receiptGroup: 2_000)

        // Act
        let units = try SyncBodies.units(body, frame: try SyncBodies.incremental(budget: budget))

        // Assert
        #expect(units.map(\.shape) == ["head:2", "head:2", "head:2!"])
        #expect(units.compactMap(\.headUnit).flatMap(\.toDeviceNumbers) == Array(0..<6))
    }

    /// A `to_device` section whose `events` is not an array is decoded whole as before: a defect, no to-device event,
    /// and the response still applies its room with the head in one final unit.
    @Test func toDeviceSectionWithoutAnEventsArrayAppliesNoToDeviceEvent() throws {
        // Arrange
        let room = RoomEntry(group: "join", id: "!a:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m1")]))
        let body = SyncBodies.response(rooms: [room], toDeviceSection: ["events": "not an array"])

        // Act
        let units = try SyncBodies.units(body, frame: try SyncBodies.incremental())

        // Assert
        #expect(units.map(\.shape) == ["rooms+head0:1!"])
        #expect(units.first?.deltas.first?.timeline.events.ids == ["$m1"])
    }

    /// Rooms after the last applicable one that belong to a group this spec version does not define hold nothing to
    /// apply: the cursor reads them while it fills the unit, so without reading ahead it still knows that unit is the
    /// last and marks it final, with no empty unit after it.
    @Test func trailingRoomsWithNothingToApplyLeaveTheLastRoomUnitFinal() throws {
        // Arrange
        let known = RoomEntry(group: "join", id: "!a:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m1")]))
        let unknown = RoomEntry(group: "future", id: "!b:example.org", value: SyncBodies.joined(stateAfter: [], timeline: [SyncBodies.event("$m2")]))

        // Act
        let units = try SyncBodies.units(SyncBodies.response(rooms: [known, unknown]), frame: try SyncBodies.incremental())

        // Assert
        #expect(units.map(\.shape) == ["rooms+head0:1!"])
        #expect(units.map(\.index) == [0])
        #expect(units.flatMap(\.deltas).map(\.room.rawValue) == ["!a:example.org"])
    }
}

/// An in-memory body that records how far into it anything was read.
final class RecordingSource: JSONByteSource {
    /// The body.
    private let bytes: [UInt8]
    /// The highest offset read since the last `forgetReads`.
    private let furthest = Mutex(0)

    /// A source over `bytes`.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The body's length.
    var byteCount: Int { bytes.count }

    /// The end of the furthest range read since the last `forgetReads`.
    var furthestRead: Int {
        furthest.withLock { $0 }
    }

    /// Starts recording afresh.
    func forgetReads() {
        furthest.withLock { $0 = 0 }
    }

    /// A copy of `range`, recorded.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        furthest.withLock { $0 = max($0, range.upperBound) }
        return Array(bytes[range])
    }
}

/// Readable views of head units for assertions.
extension SyncUnit {
    /// The head portion a unit carries, alone or with rooms.
    fileprivate var headUnit: HeadUnit? {
        switch content {
        case .head(let head): head
        case .rooms(let head, _): head
        case .statePart: nil
        }
    }
}

/// The `n` field of the test to-device events.
extension HeadUnit {
    /// The numbers the events carry, in order.
    fileprivate var toDeviceNumbers: [Int] {
        segment.toDevice.compactMap { decoded -> Int? in
            guard case .valid(let event, _) = decoded else {
                return nil
            }
            return try? event.content.view.decode(Int.self, at: "n")
        }
    }
}
