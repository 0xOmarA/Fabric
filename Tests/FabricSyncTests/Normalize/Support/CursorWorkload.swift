import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Foundation

/// A catch-up response read by `SegmentCursor` from a spill file, for the cursor's footprint bound (backbone 2.1;
/// DC 6.4; BB-A22).
///
/// The body has tuwunel's order (`rooms` before `to_device`): 200 rooms of 20 messages and 3,000 Olm-sized
/// to-device events of about 1.6 KB each (about 5 MB, the room keys of a long catch-up). The parent test writes the
/// body; an exit-test child reads it unit by unit and prints a `CursorFootprintReport`, so the footprint it samples
/// is that of a process doing nothing else.
enum CursorWorkload {
    /// The to-device events in the body.
    static let toDeviceEvents = 3_000
    /// The rooms in the body.
    static let rooms = 200
    /// The messages per room.
    static let messagesPerRoom = 20
    /// The prefix of the stdout line that carries the child's report.
    static let reportMarker = "cursor-footprint-report="

    /// Writes the body to `url`.
    static func writeBody(to url: URL) throws {
        var writer = try BodyFileWriter(url: url)
        let ciphertext = String(repeating: "Qk9C", count: 375)
        let words = String(repeating: "catch-up words ", count: 12)
        try writer.write(#"{"next_batch":"s2","rooms":{"join":{"#)
        for room in 0..<rooms {
            try writer.write(room == 0 ? "" : ",")
            try writer.write(#""!r\#(room):example.org":{"state":{"events":[]},"timeline":{"limited":true,"prev_batch":"p\#(room)","events":["#)
            for message in 0..<messagesPerRoom {
                try writer.write(message == 0 ? "" : ",")
                try writer.write(
                    #"{"type":"m.room.message","event_id":"$m\#(room)_\#(message):example.org","sender":"@creator:example.org","origin_server_ts":\#(1_700_000_000_000 + message),"content":{"msgtype":"m.text","body":"room \#(room) message \#(message) \#(words)"}}"#
                )
            }
            try writer.write("]}}")
        }
        try writer.write(#"}},"to_device":{"events":["#)
        for index in 0..<toDeviceEvents {
            try writer.write(index == 0 ? "" : ",")
            try writer.write(
                #"{"type":"m.room.encrypted","sender":"@bob:example.org","content":{"algorithm":"m.olm.v1.curve25519-aes-sha2","sender_key":"senderkey\#(index)AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","ciphertext":{"recipientkeyAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA":{"type":0,"body":"\#(index)\#(ciphertext)"}}}}"#
            )
        }
        try writer.write(#"]},"account_data":{"events":[]}}"#)
        try writer.close()
    }

    /// Reads the body at `path` unit by unit, sampling the footprint after each unit is produced (while the cursor
    /// and that unit are alive), and returns the report.
    static func read(path: String) throws -> CursorFootprintReport {
        let probe = ChildFootprint()
        let baseline = try probe.current()
        let source = try FileByteSource(url: URL(filePath: path))
        let reader = try JSONStreamReader(body: .source(source), layout: SegmentBudget.standard.streamLayout)
        let frame = ResponseFrame(
            continuity: .incremental(since: try SyncToken("s1")), scope: .delta, timelineLimit: try TimelineLimit(messagesPerRoom),
            account: try UserId("@me:example.org"), ordering: .received, budget: .standard)
        var cursor = try SegmentCursor(reader: reader, frame: frame, head: .apply(.source(source)))
        var peak = try probe.current()
        var portions: [Int] = []
        var rooms = 0
        while let unit = try cursor.next() {
            switch unit.content {
            case .head(let head):
                portions.append(head.segment.toDevice.count)
            case .rooms(let head, let units):
                portions += head.map { [$0.segment.toDevice.count] } ?? []
                rooms += units.count
            case .statePart:
                break
            }
            peak = max(peak, try probe.current())
        }
        return CursorFootprintReport(portions: portions, rooms: rooms, baseline: baseline, peak: peak)
    }
}

/// What the child saw: the to-device portion sizes in order, the rooms applied, and the footprint.
struct CursorFootprintReport: Codable, Sendable {
    /// The to-device events of each head portion, in order.
    let portions: [Int]
    /// The rooms of every room unit.
    let rooms: Int
    /// The footprint before the body was indexed.
    let baseline: UInt64
    /// The highest footprint sampled while the cursor produced units.
    let peak: UInt64

    /// How far the footprint rose above the baseline; zero when it only fell.
    var growth: UInt64 { peak - min(peak, baseline) }
}

/// The physical footprint of the running process, read with `/usr/bin/footprint` (the figure backbone 9.1's budgets
/// name); every failure throws, so a broken probe never passes for a small footprint.
struct ChildFootprint {
    /// The current physical footprint in bytes.
    func current() throws -> UInt64 {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(ProcessInfo.processInfo.processIdentifier), "-f", "bytes", "--noCategories"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, let range = output.range(of: "Footprint: ") else {
            throw ChildFootprintError.unreadable(output)
        }
        guard let bytes = UInt64(output[range.upperBound...].prefix { $0.isNumber }), bytes > 0 else {
            throw ChildFootprintError.unreadable(output)
        }
        return bytes
    }
}

/// Writes a large file in buffered appends without holding it in memory.
private struct BodyFileWriter: ~Copyable {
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

/// Why the footprint could not be read.
enum ChildFootprintError: Error {
    /// The tool failed or printed no footprint.
    case unreadable(String)
}
