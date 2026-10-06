import FabricCore
import FabricJSON
import Foundation

/// A footprint-bounded read of a large spill file, run by an exit-test child so the footprint it measures is
/// that of a process doing nothing else (backbone 2.1, 2.2; DC 6.4; attack R2-PERFORMANCE-10).
///
/// The parent test writes the body and decodes the report the child prints; the child only reads. Each case
/// names the body it expects, so the parent and the child agree on the layout without sharing state.
enum SpillWorkload: String, Codable, Sendable {
    /// A 50 MB body of 5,000 rooms followed by the head sections, read by `JSONStreamReader.items()`.
    case rooms
    /// One room whose 40,000-member state array is read part by part.
    case state

    /// The number of members `state` writes.
    static let stateMembers = 40_000

    /// Writes the body this workload reads to `url`.
    func writeBody(to url: URL) throws {
        switch self {
        case .rooms: try Self.writeLargeRoomsBody(to: url)
        case .state: try Self.writeLargeStateBody(to: url, members: Self.stateMembers)
        }
    }

    /// Reads `spill` and returns the JSON report of what was read and how far the footprint rose above
    /// `baseline`, sampled with `probe`.
    func run(spill: URL, baseline: UInt64, probe: FootprintProbe) throws -> Data {
        switch self {
        case .rooms: try JSONEncoder().encode(Self.readRooms(spill: spill, baseline: baseline, probe: probe))
        case .state: try JSONEncoder().encode(Self.readState(spill: spill, baseline: baseline, probe: probe))
        }
    }
}

extension SpillWorkload {
    /// Streams the rooms body and records the order of the yielded items, sampling the footprint every 250.
    private static func readRooms(spill: URL, baseline: UInt64, probe: FootprintProbe) throws -> RoomsStreamReport {
        let source = try FileByteSource(url: spill)
        let reader = try JSONStreamReader(body: .source(source), layout: .syncResponse)
        var items = reader.items()
        var peak = try probe.physicalFootprint()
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
                peak = max(peak, try probe.physicalFootprint())
            }
        }
        return RoomsStreamReport(
            byteCount: source.byteCount, order: order, eventCounts: eventCounts,
            footprint: FootprintSample(baseline: baseline, peak: peak))
    }

    /// Streams the state array part by part, recording each part's size and every part whose keys are out of
    /// order, sampling the footprint after each part.
    private static func readState(spill: URL, baseline: UInt64, probe: FootprintProbe) throws -> StateStreamReport {
        let reader = try JSONStreamReader(body: .source(try FileByteSource(url: spill)), layout: .syncResponse)
        guard let room = reader.members.first else { throw SpillWorkloadError.roomMissing }
        guard let state = room.partitions.first else { throw SpillWorkloadError.stateMissing }
        let roomView = try reader.view(of: room)
        var parts = try reader.parts(of: state)
        var sizes: [Int] = []
        var outOfOrderParts: [Int] = []
        var peak = try probe.physicalFootprint()
        while let part = try parts.next() {
            let first = sizes.reduce(0, +)
            sizes.append(part.elements.count)
            let keys = try part.elements.map { try $0.member("state_key").string() }
            if keys != (first..<(first + keys.count)).map({ "@member\($0):example.org" }) {
                outOfOrderParts.append(part.index)
            }
            peak = max(peak, try probe.physicalFootprint())
        }
        return StateStreamReport(
            stateCount: state.count, stateByteCount: state.range.count,
            placement: String(describing: state.placement),
            stateEventsInRoomView: try roomView.member("state").member("events").count,
            timelineEventsInRoomView: try roomView.member("timeline").member("events").count,
            partSizes: sizes, outOfOrderParts: outOfOrderParts,
            footprint: FootprintSample(baseline: baseline, peak: peak))
    }

    /// Writes a 50 MB body in tuwunel's order: 5,000 rooms of 10 events of about 1 KB, then the head sections.
    private static func writeLargeRoomsBody(to url: URL) throws {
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
    private static func writeLargeStateBody(to url: URL, members: Int) throws {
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
}

/// The physical footprint at the start of a workload and the highest sample taken while it ran.
struct FootprintSample: Codable, Equatable {
    /// The footprint before the reader was created.
    let baseline: UInt64
    /// The highest footprint sampled while reading.
    let peak: UInt64

    /// How far the footprint rose above the baseline; zero when it only fell.
    var growth: UInt64 { peak - min(peak, baseline) }
}

/// What the child saw while streaming the rooms body.
struct RoomsStreamReport: Codable {
    /// The size of the spill file.
    let byteCount: Int
    /// The yielded items in order: a section's dotted path, or `room` for a room.
    let order: [String]
    /// The timeline event count of each yielded room.
    let eventCounts: [Int]
    /// The footprint while reading.
    let footprint: FootprintSample
}

/// What the child saw while streaming the large state array.
struct StateStreamReport: Codable {
    /// The number of events in the partitioned state array.
    let stateCount: Int
    /// The size in bytes of the state array's range.
    let stateByteCount: Int
    /// The array's placement, as `String(describing:)` prints it, since the placement type is not `Codable`.
    let placement: String
    /// The state events the room's own view still holds (the partitioned array is cut out of it).
    let stateEventsInRoomView: Int
    /// The timeline events the room's own view holds.
    let timelineEventsInRoomView: Int
    /// The element count of each yielded part, in order.
    let partSizes: [Int]
    /// The indices of the parts whose state keys were not the next ones in order.
    let outOfOrderParts: [Int]
    /// The footprint while reading.
    let footprint: FootprintSample
}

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

/// Why a workload could not read its body.
enum SpillWorkloadError: Error {
    /// The state body yielded no room.
    case roomMissing
    /// The room of the state body had no partitioned array.
    case stateMissing
}
