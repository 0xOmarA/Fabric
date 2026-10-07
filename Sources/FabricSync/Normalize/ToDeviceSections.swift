internal import FabricJSON
internal import FabricProtocol

/// Where a response's to-device events are read from, in server order, and how many there are (backbone 2.1, 2.2
/// step 2; DC 6.4 "Commit order per segment" steps 2 and 3).
///
/// A catch-up can carry thousands of to-device events (3,000 queued room keys are about 5 MB of Olm ciphertext), and
/// the head is read before any room. Decoding them all up front kept every event, its bytes and the section's parsed
/// document alive until the response's last unit committed, a third of the agent's working set during BB-A22. So
/// the head records only where each `to_device.events` array is and its length, and `HeadPortions` decodes one head
/// unit's events at a time: memory holds one part of the array, never the whole section.
///
/// ```swift
/// if let streamed = try StreamedToDevice.of(range: section.range, in: body, partBudget: budget.toDevicePart) {
///     let events = ToDeviceEvents(sources: [.streamed(streamed)], count: streamed.array.count)
/// }
/// ```
struct ToDeviceEvents: Sendable {
    /// The sources in server order (one per `to_device` section; a body repeats the key only when defective).
    let sources: [ToDeviceSource]
    /// The events of every source.
    let count: Int

    /// No to-device events: a bootstrap chunk, whose head is never applied (D1), or a response without the section.
    static let none = ToDeviceEvents(sources: [], count: 0)
}

/// One `to_device` section's events.
enum ToDeviceSource: Sendable {
    /// The section's `events` array, read part by part from an index over the section's own bytes.
    case streamed(StreamedToDevice)
    /// A section whose events could not be indexed as one array (the array is absent, or the key repeats): decoded
    /// whole as before, which yields its events or nothing; such a section is tiny or defective.
    case decoded([Decoded<ToDeviceEvent>])

    /// The events of the source.
    var count: Int {
        switch self {
        case .streamed(let streamed): streamed.array.count
        case .decoded(let events): events.count
        }
    }
}

/// A `to_device.events` array indexed for reading in parts.
///
/// The stream reader partitions arrays only inside members of its fan-out object, and `to_device` is a head section.
/// `SectionMemberSource` presents the section's bytes as the only member of a one-member fan-out object, so a second
/// reader indexes exactly that section (pass 1 over its bytes only, in 64 KiB chunks for a spilled body) and yields
/// its `events` array in parts of one head segment each (`SegmentBudget.toDevicePart`).
struct StreamedToDevice: Sendable {
    /// The reader over the wrapped section.
    let reader: JSONStreamReader
    /// The section's `events` array.
    let array: IndexedArray

    /// The streamed events of the section at `range` of `body`, or `nil` when the section has no single `events`
    /// array (not an object, no `events`, `events` not an array, or the key repeated), which the caller decodes whole.
    static func of(range: Range<Int>, in body: JSONBody, partBudget: PartBudget) throws(JSONStreamError) -> StreamedToDevice? {
        let base: any JSONByteSource =
            switch body {
            case .memory(let bytes): ByteArraySource(bytes: bytes)
            case .source(let source): source
            }
        let layout = JSONStreamLayout(fanOutKey: SectionMemberSource.fanOutKey, partitionPaths: [["events"]], partBudget: partBudget)
        let reader = try JSONStreamReader(body: .source(SectionMemberSource(base: base, section: range)), layout: layout)
        guard reader.members.count == 1, let member = reader.members.first, member.arrays.count == 1, let array = member.arrays.first else {
            return nil
        }
        return StreamedToDevice(reader: reader, array: array)
    }
}

/// The bytes of one head section seen as `{"s":{"g":{"m": <section>}}}`: the section becomes the only member of a
/// fan-out object, so `JSONStreamReader` can partition its arrays. Only the wrapper's few bytes are held; the
/// section's bytes are read from the body's source by range.
struct SectionMemberSource: JSONByteSource {
    /// The fan-out key of the wrapper.
    static let fanOutKey: JSONKey = "s"
    /// The wrapper's bytes before the section.
    private static let prefix = Array(#"{"s":{"g":{"m":"#.utf8)
    /// The wrapper's bytes after the section.
    private static let suffix = Array("}}}".utf8)

    /// The body's bytes.
    private let base: any JSONByteSource
    /// The section's range in `base`.
    private let section: Range<Int>

    /// A wrapper around the section at `section` of `base`.
    init(base: any JSONByteSource, section: Range<Int>) {
        self.base = base
        self.section = section
    }

    /// The wrapper's length.
    var byteCount: Int {
        Self.prefix.count + section.count + Self.suffix.count
    }

    /// The bytes of `range` of the wrapper: the pieces of the prefix, the section and the suffix it covers.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        let sectionStart = Self.prefix.count
        let suffixStart = sectionStart + section.count
        guard range.lowerBound >= 0, range.upperBound <= byteCount else {
            throw .unreadable(offset: range.lowerBound)
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(range.count)
        let head = range.clamped(to: 0..<sectionStart)
        bytes += Self.prefix[head]
        let middle = range.clamped(to: sectionStart..<suffixStart)
        if !middle.isEmpty {
            let shift = section.lowerBound - sectionStart
            do {
                bytes += try base.read((middle.lowerBound + shift)..<(middle.upperBound + shift))
            } catch {
                throw .unreadable(offset: middle.lowerBound)
            }
        }
        let tail = range.clamped(to: suffixStart..<byteCount)
        bytes += Self.suffix[(tail.lowerBound - suffixStart)..<(tail.upperBound - suffixStart)]
        return bytes
    }
}

/// An in-memory body read by range, so a to-device array of a body under the spill threshold is read in parts the
/// same way as a spilled one.
struct ByteArraySource: JSONByteSource {
    /// The body.
    private let bytes: [UInt8]

    /// A source over `bytes`.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The body's length.
    var byteCount: Int { bytes.count }

    /// A copy of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        return Array(bytes[range])
    }
}
