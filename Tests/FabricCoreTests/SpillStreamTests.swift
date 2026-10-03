import Darwin
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The stream reader over real spill files through `FileByteSource` (backbone 2.1, 2.2; DC 6.4; attack
/// R2-PERFORMANCE-10). Serialized, so the footprint probes of the two large tests never overlap.
@Suite(.serialized) struct SpillStreamTests {
    /// Writes a large file in buffered appends without holding it in memory.
    private struct StreamingFileWriter: ~Copyable {
        /// The open file.
        private let handle: FileHandle
        /// Bytes not yet written.
        private var buffer: [UInt8] = []

        /// Creates or truncates the file at `url`.
        init(url: URL) throws {
            FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
            handle = try FileHandle(forWritingTo: url)
            buffer.reserveCapacity(1 << 20)
        }

        /// Appends text.
        mutating func write(_ text: String) throws {
            buffer.append(contentsOf: text.utf8)
            if buffer.count >= 1 << 20 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }

        /// Flushes and closes.
        consuming func close() throws {
            try handle.write(contentsOf: buffer)
            try handle.close()
        }
    }

    /// A scratch folder removed by the caller.
    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "fabric-spill-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The process's physical footprint in bytes (what `footprint` and Activity Monitor report).
    private func physicalFootprint() -> UInt64 {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { raw in
                unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V4, raw)
            }
        }
        return status == 0 ? info.ri_phys_footprint : 0
    }

    /// Writes a 50 MB body in tuwunel's order: 5,000 rooms of 10 events of about 1 KB, then the head sections.
    private func writeLargeRoomsBody(to url: URL) throws {
        var writer = try StreamingFileWriter(url: url)
        let padding = String(repeating: "x", count: 900)
        try writer.write(#"{"next_batch":"s1","rooms":{"join":{"#)
        for room in 0..<5_000 {
            try writer.write(room == 0 ? "" : ",")
            try writer.write(#""!room\#(room):example.org":{"timeline":{"limited":false,"events":["#)
            for event in 0..<10 {
                try writer.write(event == 0 ? "" : ",")
                try writer.write(
                    #"{"type":"m.room.message","event_id":"$e\#(room)_\#(event)","sender":"@u:example.org","content":{"msgtype":"m.text","body":"\#(padding)"}}"#
                )
            }
            try writer.write("]}}")
        }
        try writer.write(#"}},"to_device":{"events":[{"type":"m.room_key"}]},"account_data":{"events":[]}}"#)
        try writer.close()
    }

    /// Writes one room whose state array holds `members` member events, then a head section.
    private func writeLargeStateBody(to url: URL, members: Int) throws {
        var writer = try StreamingFileWriter(url: url)
        try writer.write(#"{"next_batch":"s2","rooms":{"join":{"!big:example.org":{"state":{"events":["#)
        for member in 0..<members {
            try writer.write(member == 0 ? "" : ",")
            try writer.write(
                #"{"type":"m.room.member","state_key":"@member\#(member):example.org","sender":"@member\#(member):example.org","event_id":"$m\#(member)","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"Member number \#(member) of the large room","avatar_url":"mxc://example.org/abcdefghijklmnopqrstuvwxyz"}}"#
            )
        }
        try writer.write(#"]},"timeline":{"events":[{"type":"m.room.message","event_id":"$t"}]}}}},"to_device":{"events":[]}}"#)
        try writer.close()
    }

    /// Footprint bound: a 50 MB spill file is read with the physical footprint growing by less than 24 MB,
    /// far below the body itself (weaker oracle: an in-process probe of the process footprint).
    @Test func streamReaderYieldsRoomsWithinFixedMemory() throws {
        // Arrange
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let spill = scratch.appending(path: "sync.json")
        try writeLargeRoomsBody(to: spill)
        let source = try FileByteSource(url: spill)
        let baseline = physicalFootprint()

        // Act
        let reader = try JSONStreamReader(body: .source(source), layout: .syncResponse)
        var items = reader.items()
        var peak = physicalFootprint()
        var order: [String] = []
        var eventCounts: [Int] = []
        while let item = try items.next() {
            switch item {
            case .section(let section, _):
                order.append(section.path.map(\.rawValue).joined(separator: "."))
            case .member(_, let view):
                order.append("room")
                eventCounts.append(try view.member("timeline").member("events").count)
            }
            if order.count % 250 == 0 {
                peak = max(peak, physicalFootprint())
            }
        }

        // Assert
        #expect(source.byteCount > 50_000_000)
        #expect(Array(order.prefix(3)) == ["next_batch", "to_device", "account_data"])
        #expect(order.dropFirst(3).allSatisfy { $0 == "room" })
        #expect(eventCounts.count == 5_000)
        #expect(eventCounts.allSatisfy { $0 == 10 })
        #expect(peak - min(peak, baseline) < 24_000_000, "footprint grew by \(peak - min(peak, baseline)) bytes")
    }

    /// Footprint bound: a 40,000-member state array (about 11 MB) is yielded in parts of at most 2,000 events
    /// with the footprint growing by less than 8 MB (weaker oracle: an in-process probe).
    @Test func stateArrayStreamsInPartsWithinFixedMemory() throws {
        // Arrange
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let spill = scratch.appending(path: "sync.json")
        try writeLargeStateBody(to: spill, members: 40_000)
        let baseline = physicalFootprint()

        // Act
        let reader = try JSONStreamReader(body: .source(try FileByteSource(url: spill)), layout: .syncResponse)
        let room = try #require(reader.members.first)
        let state = try #require(room.partitions.first)
        let roomView = try reader.view(of: room)
        var parts = try reader.parts(of: state)
        var sizes: [Int] = []
        var outOfOrderParts: [Int] = []
        var peak = physicalFootprint()
        while let part = try parts.next() {
            let first = sizes.reduce(0, +)
            sizes.append(part.elements.count)
            let keys = try part.elements.map { try $0.member("state_key").string() }
            if keys != (first..<(first + keys.count)).map({ "@member\($0):example.org" }) {
                outOfOrderParts.append(part.index)
            }
            peak = max(peak, physicalFootprint())
        }

        // Assert
        #expect(state.count == 40_000)
        #expect(state.range.count > 10_000_000)
        #expect(state.placement == .partitioned)
        #expect(try roomView.member("state").member("events").count == 0)
        #expect(try roomView.member("timeline").member("events").count == 1)
        #expect(sizes == Array(repeating: 2_000, count: 20))
        #expect(outOfOrderParts.isEmpty)
        #expect(peak - min(peak, baseline) < 8_000_000, "footprint grew by \(peak - min(peak, baseline)) bytes")
    }

    @Test func missingOrShortenedSpillFileIsUnreadableNotEmpty() throws {
        // Arrange
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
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
}
