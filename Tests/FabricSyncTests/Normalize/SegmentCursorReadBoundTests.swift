import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Synchronization
import Testing

/// The cursor holds the head's to-device events one portion at a time (backbone 2.1; DC 6.4; BB-A22): decoding the
/// whole `to_device` section up front kept its bytes, its tape and every event alive for the whole response. Checked
/// by the byte ranges the cursor reads from the body's source at each step, never by a memory reading: the source
/// records every range read, and each step is one `SegmentCursor.next()` (the first is the cursor's creation, which
/// only indexes the section, streaming it once in 64 KiB chunks and keeping none of it).
struct SegmentCursorReadBoundTests {
    /// 250 Olm-sized to-device events (about 1.6 KB each, 400 KB in all) after 3 rooms of 5 messages, in tuwunel's
    /// order, under head segments of 25 events: the head comes first in ten portions of 25 in server order, each read
    /// in its own step (the step reads every byte of its portion's events) and no step reads more of the section than
    /// its own portion plus the part tokenizer's two 64 KiB chunks, less than half the section; every room is applied.
    @Test func toDeviceReadsNeverExceedOnePartPerCursorStep() throws {
        // Arrange
        let body = CursorBody()
        let budget = try SegmentBudget(toDeviceEvents: 25, rooms: 100, events: 100, bytes: 128 * 1_024, partEvents: 500, partBytes: 512 * 1_024, receiptGroup: 500)
        let source = RangeRecordingSource(bytes: body.bytes)
        let reader = try JSONStreamReader(body: .source(source), layout: budget.streamLayout)
        _ = source.takeReads()

        // Act
        var cursor = try SegmentCursor(reader: reader, frame: try SyncBodies.incremental(budget: budget), head: .apply(.source(source)))
        var steps = [CursorStep(portion: [], rooms: 0, reads: source.takeReads())]
        while let unit = try cursor.next() {
            steps.append(CursorStep(unit: unit, reads: source.takeReads()))
        }

        // Assert
        let heads = steps.dropFirst().filter { !$0.portion.isEmpty }
        #expect(heads.map(\.portion.count) == Array(repeating: 25, count: 10))
        #expect(heads.flatMap(\.portion) == Array(CursorBody.firstNumber..<(CursorBody.firstNumber + CursorBody.toDeviceEvents)))
        #expect(steps.map(\.rooms).reduce(0, +) == CursorBody.rooms)
        for step in heads {
            let span = body.span(of: step.portion)
            #expect(step.covers(span), "portion \(step.portion.first ?? -1) was not read in its own step")
            #expect(step.bytesRead(within: body.toDevice) <= span.count + 2 * 64 * 1_024)
        }
        #expect(steps.dropFirst().allSatisfy { $0.bytesRead(within: body.toDevice) < body.toDevice.count / 2 })
    }
}

/// A catch-up body in tuwunel's order (`rooms` before `to_device`), whose to-device events all have one length, so
/// the byte range of any run of them is known.
private struct CursorBody {
    /// The to-device events.
    static let toDeviceEvents = 250
    /// The rooms.
    static let rooms = 3
    /// The messages per room.
    static let messagesPerRoom = 5
    /// The `n` of the first to-device event: every `n` has four digits, so every event has one length.
    static let firstNumber = 1_000

    /// The body.
    let bytes: [UInt8]
    /// The range of the `to_device` section's value.
    let toDevice: Range<Int>
    /// Where the first to-device event starts.
    private let firstEvent: Int
    /// Each to-device event's length.
    private let eventLength: Int

    /// The body.
    init() {
        var text = #"{"next_batch":"s2","rooms":{"join":{"#
        for room in 0..<Self.rooms {
            text += room == 0 ? "" : ","
            text += #""!r\#(room):example.org":{"state":{"events":[]},"timeline":{"limited":true,"prev_batch":"p\#(room)","events":["#
            text += (0..<Self.messagesPerRoom).map { message in
                #"{"type":"m.room.message","event_id":"$m\#(room)_\#(message):example.org","sender":"@creator:example.org","origin_server_ts":\#(1_700_000_000_000 + message),"content":{"msgtype":"m.text","body":"room \#(room) message \#(message)"}}"#
            }.joined(separator: ",")
            text += "]}}"
        }
        text += #"}},"to_device":"#
        let sectionStart = text.utf8.count
        text += #"{"events":["#
        let firstEvent = text.utf8.count
        let ciphertext = String(repeating: "Qk9C", count: 375)
        let events = (0..<Self.toDeviceEvents).map { index in
            let number = String(index + 10_000)
            return #"{"type":"m.room.encrypted","sender":"@bob:example.org","content":{"n":\#(Self.firstNumber + index),"algorithm":"m.olm.v1.curve25519-aes-sha2","sender_key":"senderkey\#(number)","ciphertext":{"recipientkey":{"type":0,"body":"\#(number)\#(ciphertext)"}}}}"#
        }
        text += events.joined(separator: ",")
        text += "]}"
        let sectionEnd = text.utf8.count
        text += #","account_data":{"events":[]}}"#
        bytes = Array(text.utf8)
        toDevice = sectionStart..<sectionEnd
        self.firstEvent = firstEvent
        eventLength = events[0].utf8.count
    }

    /// The byte range from the first to the last of the events numbered `portion` (consecutive, in order).
    func span(of portion: [Int]) -> Range<Int> {
        guard let first = portion.first.map({ $0 - Self.firstNumber }), let last = portion.last.map({ $0 - Self.firstNumber }) else {
            return firstEvent..<firstEvent
        }
        return (firstEvent + first * (eventLength + 1))..<(firstEvent + last * (eventLength + 1) + eventLength)
    }
}

/// One step of the cursor: the to-device numbers of the head portion it yielded, the rooms it yielded and the ranges
/// it read.
private struct CursorStep {
    /// The `n` of the to-device events of its head portion, in order (none when it yielded no head portion).
    let portion: [Int]
    /// The rooms of its room units.
    let rooms: Int
    /// The ranges read from the source during the step, in order.
    let reads: [Range<Int>]

    /// A step's record from its parts.
    init(portion: [Int], rooms: Int, reads: [Range<Int>]) {
        self.portion = portion
        self.rooms = rooms
        self.reads = reads
    }

    /// The step that yielded `unit` while reading `reads`.
    init(unit: SyncUnit, reads: [Range<Int>]) {
        switch unit.content {
        case .head(let head):
            self.init(portion: head.toDeviceNumbers, rooms: 0, reads: reads)
        case .rooms(let head, let units):
            self.init(portion: head?.toDeviceNumbers ?? [], rooms: units.count, reads: reads)
        case .statePart:
            self.init(portion: [], rooms: 0, reads: reads)
        }
    }

    /// The bytes of its reads that fall inside `range`.
    func bytesRead(within range: Range<Int>) -> Int {
        reads.reduce(0) { $0 + $1.clamped(to: range).count }
    }

    /// Whether its reads together cover every byte of `span`.
    func covers(_ span: Range<Int>) -> Bool {
        var next = span.lowerBound
        for read in reads.sorted(by: { $0.lowerBound < $1.lowerBound }) where read.lowerBound <= next {
            next = max(next, read.upperBound)
        }
        return next >= span.upperBound
    }
}

/// The `n` field of the to-device events of a head unit.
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

/// An in-memory body that records every range read from it.
private final class RangeRecordingSource: JSONByteSource {
    /// The body.
    private let bytes: [UInt8]
    /// The ranges read since the last `takeReads()`.
    private let ranges = Mutex<[Range<Int>]>([])

    /// A source over `bytes`.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The body's length.
    var byteCount: Int { bytes.count }

    /// The ranges read since the last call, in order; the record starts afresh.
    func takeReads() -> [Range<Int>] {
        ranges.withLock { ranges in
            defer { ranges = [] }
            return ranges
        }
    }

    /// A copy of `range`, recorded.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        ranges.withLock { $0.append(range) }
        return Array(bytes[range])
    }
}
