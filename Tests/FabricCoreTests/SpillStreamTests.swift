import FabricCore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The stream reader over spill files (backbone 2.1, 2.2; DC 6.4; attack R2-PERFORMANCE-10): `FileByteSource` reads
/// exact ranges, and the reader asks a source only for bounded ranges, counted by a recording source. Pass 1 reads the
/// body once in 64 KiB chunks, pass 2 reads each yielded room once, exactly its own bytes, and a partitioned state array
/// is read part by part, each part's reads staying within that part and one chunk. These counts replace the footprint
/// bounds once measured in exit-test children: a reader that held the body, or a part's neighbours, reads differently.
@Suite(.scratchDirectory) struct SpillStreamTests {
    /// The chunk the reader reads a source in.
    private static let chunk = 64 * 1_024

    /// Bodies of 100 and 800 rooms (about 0.12 and 0.9 MB), rooms first and the head sections last as tuwunel writes
    /// them: pass 1 reads each body in consecutive 64 KiB chunks covering it exactly once, and pass 2 yields
    /// `next_batch`, `to_device` and `account_data` and then every room, each item with exactly one read of exactly its
    /// own range, so the largest read is one chunk at both sizes and the largest room read is the same.
    @Test func streamReaderReadsAtMostOneChunkPerRoom() throws {
        // Arrange
        let bodies = [100, 800].map { RecordingBody(bytes: Self.roomsBody(rooms: $0)) }

        // Act
        let runs = try bodies.map { body in try Self.streamItems(body) }

        // Assert
        for (run, body) in zip(runs, bodies) {
            #expect(run.indexReads == stride(from: 0, to: body.byteCount, by: Self.chunk).map { $0..<min($0 + Self.chunk, body.byteCount) })
            #expect(run.itemReads == run.itemRanges.map { [$0] })
        }
        #expect(runs.map(\.order) == [Self.order(rooms: 100), Self.order(rooms: 800)])
        #expect(runs.map(\.eventCounts) == [Array(repeating: 5, count: 100), Array(repeating: 5, count: 800)])
        #expect(runs.map(\.largestRead) == [Self.chunk, Self.chunk])
        #expect(runs[0].largestItemRead == runs[1].largestItemRead)
    }

    /// A room whose 6,000-member state array (about 0.6 MB) is partitioned is read in three parts of 2,000 members in
    /// state-key order, the room's own view holding no state event and its one timeline event. Building the room's view
    /// reads only the room's bytes outside the state array, apart from at most a chunk at either edge of it. The reads
    /// made when the parts are created count towards the first part; every read is at most one chunk, the reads made
    /// for each part cover that part's bytes, lie within them and one chunk on either side, and add up to at most twice
    /// the part (the boundary scan and the part's own read) and two chunks.
    @Test func stateArrayIsReadOnePartAtATime() throws {
        // Arrange
        let members = 6_000
        let body = RecordingBody(bytes: Self.stateBody(members: members))
        let reader = try JSONStreamReader(body: .source(body), layout: .syncResponse)
        let room = try #require(reader.members.first)
        let state = try #require(room.partitions.first)
        _ = body.takeReads()

        // Act
        let roomView = try reader.view(of: room)
        let viewReads = body.takeReads()
        var parts = try reader.parts(of: state)
        var pending = body.takeReads()
        var sizes: [Int] = []
        var keys: [String] = []
        var partReads: [[Range<Int>]] = []
        var partRanges: [Range<Int>] = []
        while let part = try parts.next() {
            sizes.append(part.elements.count)
            keys += try part.elements.map { try $0.member("state_key").string() }
            partReads.append(pending + body.takeReads())
            pending = []
            partRanges.append(Self.range(of: part.index, members: part.elements.count, in: state.range))
        }

        // Assert
        let interior = (state.range.lowerBound + Self.chunk)..<(state.range.upperBound - Self.chunk)
        #expect(state.placement == .partitioned)
        #expect(state.count == members)
        #expect(try roomView.member("state").member("events").count == 0)
        #expect(try roomView.member("timeline").member("events").count == 1)
        #expect(!viewReads.isEmpty)
        #expect(viewReads.allSatisfy { $0.count <= Self.chunk && $0.lowerBound >= room.range.lowerBound && $0.upperBound <= room.range.upperBound })
        #expect(viewReads.allSatisfy { !$0.overlaps(interior) })
        #expect(viewReads.reduce(0) { $0 + $1.count } <= room.range.count - state.range.count + 2 * Self.chunk)
        #expect(sizes == [2_000, 2_000, 2_000])
        #expect(keys == (0..<members).map { Self.member($0) })
        #expect(partReads.count == 3)
        for (reads, part) in zip(partReads, partRanges) {
            #expect(Self.covers(reads, part))
            #expect(reads.allSatisfy { $0.count <= Self.chunk })
            #expect(reads.allSatisfy { $0.lowerBound >= part.lowerBound - Self.chunk && $0.upperBound <= part.upperBound + Self.chunk })
            #expect(reads.reduce(0) { $0 + $1.count } <= 2 * part.count + 2 * Self.chunk)
        }
    }

    /// A range longer than one 64 KiB read comes back byte for byte, and a file shortened past the first
    /// chunks is unreadable at the exact offset where it ends (backbone 2.1).
    @Test func longRangeIsReadExactlyAcrossChunksAndShortenedAtTheFailingOffset() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")
        let spill = scratch.appending(path: "sync.json")
        let bytes = (0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) }
        try Data(bytes).write(to: spill)
        let source = try FileByteSource(url: spill)

        // Act
        let middle = try source.read(1_000..<151_000)
        try Data(bytes.prefix(130_001)).write(to: spill)
        let shortened = Result { try source.read(65_000..<200_000) }

        // Assert
        #expect(middle == Array(bytes[1_000..<151_000]))
        #expect(throws: JSONByteSourceError.unreadable(offset: 130_001)) { try shortened.get() }
    }

    /// A spill file that vanished or was shortened after it was opened is reported as missing or unreadable
    /// at the failing offset, never read as an empty or truncated body (backbone 2.1).
    @Test func missingOrShortenedSpillFileIsUnreadableNotEmpty() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")
        let spill = scratch.appending(path: "sync.json")
        try Data(#"{"next_batch":"s1","to_device":{"events":[]}}"#.utf8).write(to: spill)
        let source = try FileByteSource(url: spill)
        try Data(#"{"next_batch""#.utf8).write(to: spill)

        // Act
        let missing = Result { try FileByteSource(url: scratch.appending(path: "absent.json")) }
        let shortened = Result { try source.read(0..<source.byteCount) }

        // Assert
        #expect(throws: FileByteSourceError.missing) { try missing.get() }
        #expect(throws: JSONByteSourceError.unreadable(offset: 13)) { try shortened.get() }
        #expect(source.byteCount == 45)
    }

    /// Streams every item of `body`, recording pass 1's reads, the reads each item cost and what the items were.
    private static func streamItems(_ body: RecordingBody) throws -> ItemsRun {
        let reader = try JSONStreamReader(body: .source(body), layout: .syncResponse)
        let indexReads = body.takeReads()
        var items = reader.items()
        var order: [String] = []
        var eventCounts: [Int] = []
        var itemReads: [[Range<Int>]] = []
        var itemRanges: [Range<Int>] = []
        while let item = try items.next() {
            itemReads.append(body.takeReads())
            switch item {
            case .section(let section, _):
                order.append(section.path.map(\.rawValue).joined(separator: "."))
                itemRanges.append(section.range)
            case .member(let member, let view):
                order.append("room")
                eventCounts.append(try view.member("timeline").member("events").count)
                itemRanges.append(member.range)
            }
        }
        return ItemsRun(indexReads: indexReads, itemReads: itemReads, itemRanges: itemRanges, order: order, eventCounts: eventCounts)
    }

    /// The order `items()` yields a rooms body in: the head sections, then every room.
    private static func order(rooms: Int) -> [String] {
        ["next_batch", "to_device", "account_data"] + Array(repeating: "room", count: rooms)
    }

    /// A body in tuwunel's order: `rooms` joined rooms of 5 messages of about 220 bytes, every room of one length, then
    /// the head sections.
    private static func roomsBody(rooms: Int) -> [UInt8] {
        let padding = String(repeating: "x", count: 120)
        var text = #"{"rooms":{"join":{"#
        for index in 0..<rooms {
            let room = padded(index)
            text += index == 0 ? "" : ","
            text += #""!room\#(room):example.org":{"timeline":{"limited":false,"events":["#
            text += (0..<5).map { event in
                #"{"type":"m.room.message","event_id":"$e\#(room)_\#(event)","sender":"@u:example.org","content":{"msgtype":"m.text","body":"\#(padding)"}}"#
            }.joined(separator: ",")
            text += "]}}"
        }
        text += #"}},"next_batch":"s1","to_device":{"events":[{"type":"m.room_key"}]},"account_data":{"events":[]}}"#
        return Array(text.utf8)
    }

    /// One room whose state array holds `members` member events of one size, then its timeline and a head section.
    private static func stateBody(members: Int) -> [UInt8] {
        var text = #"{"next_batch":"s2","rooms":{"join":{"!big:example.org":{"state":{"events":["#
        text += (0..<members).map { stateEvent($0) }.joined(separator: ",")
        text += #"]},"timeline":{"events":[{"type":"m.room.message","event_id":"$t"}]}}}},"to_device":{"events":[]}}"#
        return Array(text.utf8)
    }

    /// The member event of member `index`; every one has the same length.
    private static func stateEvent(_ index: Int) -> String {
        let id = member(index)
        return #"{"type":"m.room.member","state_key":"\#(id)","sender":"\#(id)","content":{"membership":"join"}}"#
    }

    /// The user ID of member `index`, zero-padded so every member event has the same length.
    private static func member(_ index: Int) -> String {
        "@member" + padded(index) + ":example.org"
    }

    /// `index` in five digits.
    private static func padded(_ index: Int) -> String {
        let digits = String(index)
        return String(repeating: "0", count: max(5 - digits.count, 0)) + digits
    }

    /// Whether the union of `reads` contains every byte of `range`.
    private static func covers(_ reads: [Range<Int>], _ range: Range<Int>) -> Bool {
        var reached = range.lowerBound
        for read in reads.sorted(by: { $0.lowerBound < $1.lowerBound }) where read.lowerBound <= reached {
            reached = max(reached, read.upperBound)
        }
        return reached >= range.upperBound
    }

    /// The bytes of part `index` of equal parts of `members` events inside the array at `array`: the array's `[`, the
    /// earlier parts' events with their commas, then this part's events.
    private static func range(of index: Int, members: Int, in array: Range<Int>) -> Range<Int> {
        let event = stateEvent(0).utf8.count
        let start = array.lowerBound + 1 + index * members * (event + 1)
        return start..<(start + members * (event + 1) - 1)
    }
}

/// What streaming the items of a body read and yielded.
private struct ItemsRun {
    /// The reads of pass 1, in order.
    let indexReads: [Range<Int>]
    /// The reads each item cost, in yield order.
    let itemReads: [[Range<Int>]]
    /// The range of each item, in yield order.
    let itemRanges: [Range<Int>]
    /// The yielded items: a section's dotted path, or `room` for a room.
    let order: [String]
    /// The timeline event count of each yielded room.
    let eventCounts: [Int]

    /// The longest single read of either pass.
    var largestRead: Int {
        (indexReads + itemReads.flatMap { $0 }).map(\.count).max() ?? 0
    }

    /// The longest single read of pass 2.
    var largestItemRead: Int {
        itemReads.flatMap { $0 }.map(\.count).max() ?? 0
    }
}

/// A body in memory read by range, recording every range read until the reads are taken.
private final class RecordingBody: JSONByteSource, Sendable {
    /// The bytes.
    private let bytes: [UInt8]
    /// The ranges read since the last `takeReads()`.
    private let reads = Mutex<[Range<Int>]>([])

    /// A body of `bytes`.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The number of bytes.
    var byteCount: Int { bytes.count }

    /// The bytes of `range`, recorded.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        reads.withLock { $0.append(range) }
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        return Array(bytes[range])
    }

    /// The ranges read since the last call, forgotten.
    func takeReads() -> [Range<Int>] {
        reads.withLock { reads in
            defer { reads = [] }
            return reads
        }
    }
}
