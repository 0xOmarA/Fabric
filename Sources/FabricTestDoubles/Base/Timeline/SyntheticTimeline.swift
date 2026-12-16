package import FabricCore
internal import FabricTestTime

/// A deterministic account's worth of rooms and messages, the content that app benchmarks and store tests
/// seed a store with (DC 17, ES 1.10).
///
/// The timeline is a pure function of its spec: `room(at:)` derives room `index` from the seed and the index
/// alone, so any room is available without generating the ones before it, and two runs, or two machines,
/// produce identical rooms. Writing it into a store is `SyntheticTimelineSeeder`'s job; this type only says
/// what the content is.
///
/// ```swift
/// let timeline = SyntheticTimeline(try SyntheticTimelineSpec(seed: 1, roomCount: 2_000, eventsPerRoom: 20))
/// let newest = try timeline.room(at: 0)
/// ```
package struct SyntheticTimeline: Sendable, Equatable {
    /// What the timeline is made from.
    package let spec: SyntheticTimelineSpec

    /// The timeline of `spec`.
    package init(_ spec: SyntheticTimelineSpec) {
        self.spec = spec
    }

    /// The room at `index`, from `0` to `spec.roomCount - 1`.
    package func room(at index: Int) throws(SyntheticTimelineError) -> SyntheticRoom {
        guard (0..<spec.roomCount).contains(index) else {
            throw .roomIndexOutOfRange(index, count: spec.roomCount)
        }
        do {
            return try generate(at: index)
        } catch {
            throw .invalidIdentifier(error)
        }
    }

    /// What every room and event of the timeline hashes to, computed without a store.
    package func digest() throws(SyntheticTimelineError) -> SyntheticTimelineDigest {
        var digester = SyntheticTimelineDigester()
        for index in 0..<spec.roomCount {
            digester.add(try room(at: index))
        }
        return digester.finish()
    }

    /// Derives room `index` from the seed and the index alone.
    private func generate(at index: Int) throws(IdentifierError) -> SyntheticRoom {
        var generator = SplitMix64(mixing: spec.seed, stream: UInt64(index))
        let roomId = try RoomId(SyntheticContent.roomId(&generator))
        let senders = try (0..<spec.senderCount).map { (sender: Int) throws(IdentifierError) -> UserId in
            try UserId(SyntheticContent.userId(index: sender))
        }
        var timestamp = spec.firstEventMilliseconds
        let events = try (0..<spec.eventsPerRoom).map { (position: Int) throws(IdentifierError) -> SyntheticEvent in
            timestamp += Int64.random(in: 1_000...600_000, using: &generator)
            return try event(at: position, timestamp: timestamp, among: senders, generator: &generator)
        }
        return SyntheticRoom(index: index, roomId: roomId, name: "Room \(index)", events: events)
    }

    /// One message at `timestamp`; the senders take turns.
    private func event(at position: Int, timestamp: Int64, among senders: [UserId], generator: inout SplitMix64)
        throws(IdentifierError) -> SyntheticEvent
    {
        SyntheticEvent(
            position: position, eventId: try EventId(SyntheticContent.eventId(&generator)),
            sender: senders[position % senders.count], originServerTimestamp: timestamp,
            body: SyntheticContent.messageBody(&generator))
    }
}

/// How big a synthetic timeline is, and the seed that fixes its content.
package struct SyntheticTimelineSpec: Sendable, Equatable {
    /// Fixes every identifier, timestamp and message.
    package let seed: UInt64
    /// The number of rooms.
    package let roomCount: Int
    /// Messages in each room.
    package let eventsPerRoom: Int
    /// Distinct senders that take turns in every room.
    package let senderCount: Int
    /// The timestamp of every room's first message, a fixed instant so the content never depends on the
    /// clock.
    package let firstEventMilliseconds: Int64

    /// A validated spec: at least one room and one sender, and no negative event count.
    package init(
        seed: UInt64, roomCount: Int, eventsPerRoom: Int, senderCount: Int = 5,
        firstEventMilliseconds: Int64 = 1_760_000_000_000
    ) throws(SyntheticTimelineError) {
        guard roomCount >= 1 else {
            throw .noRooms
        }
        guard eventsPerRoom >= 0 else {
            throw .negativeEventCount(eventsPerRoom)
        }
        guard senderCount >= 1 else {
            throw .noSenders
        }
        self.seed = seed
        self.roomCount = roomCount
        self.eventsPerRoom = eventsPerRoom
        self.senderCount = senderCount
        self.firstEventMilliseconds = firstEventMilliseconds
    }
}

/// One synthetic room with its messages, oldest first.
package struct SyntheticRoom: Sendable, Equatable {
    /// The room's place in the timeline, `0` first.
    package let index: Int
    /// The room ID.
    package let roomId: RoomId
    /// The display name.
    package let name: String
    /// The messages in order.
    package let events: [SyntheticEvent]

    /// The timestamp of the newest message, which orders the room list; absent for a room with no messages.
    package var lastActivityMilliseconds: Int64? {
        events.last?.originServerTimestamp
    }

    /// A room from its parts.
    package init(index: Int, roomId: RoomId, name: String, events: [SyntheticEvent]) {
        self.index = index
        self.roomId = roomId
        self.name = name
        self.events = events
    }
}

/// One synthetic message.
package struct SyntheticEvent: Sendable, Equatable {
    /// The message's place in its room, `0` oldest.
    package let position: Int
    /// The event ID.
    package let eventId: EventId
    /// The sender.
    package let sender: UserId
    /// The `origin_server_ts`.
    package let originServerTimestamp: Int64
    /// The plain-text body.
    package let body: String

    /// An event from its parts.
    package init(position: Int, eventId: EventId, sender: UserId, originServerTimestamp: Int64, body: String) {
        self.position = position
        self.eventId = eventId
        self.sender = sender
        self.originServerTimestamp = originServerTimestamp
        self.body = body
    }
}

/// A fingerprint of a timeline's rooms and of its events, equal exactly when the content is.
///
/// Two hashes rather than one so a mismatch says which half differs, and so a store read back in two queries
/// can be compared without merging the queries.
package struct SyntheticTimelineDigest: Sendable, Hashable, CustomStringConvertible {
    /// The hash over every room's index, ID, name and last activity.
    package let rooms: UInt64
    /// The hash over every event's room, position, ID, sender, timestamp and body.
    package let events: UInt64

    /// A digest from its two hashes.
    package init(rooms: UInt64, events: UInt64) {
        self.rooms = rooms
        self.events = events
    }

    /// `rooms/events` in hexadecimal, for failure messages.
    package var description: String { "\(String(rooms, radix: 16))/\(String(events, radix: 16))" }
}

/// Accumulates a `SyntheticTimelineDigest` from rooms or from rows read back out of a store.
///
/// FNV-1a over length-prefixed fields, so `("ab", "c")` and `("a", "bc")` hash differently.
package struct SyntheticTimelineDigester: Sendable {
    /// The room hash so far.
    private var rooms = FNV1a()
    /// The event hash so far.
    private var events = FNV1a()

    /// An empty digester.
    package init() {}

    /// Adds a room and all of its events.
    package mutating func add(_ room: SyntheticRoom) {
        addRoom(
            index: room.index, roomId: room.roomId.rawValue, name: room.name,
            lastActivityMilliseconds: room.lastActivityMilliseconds)
        room.events.forEach { event in
            addEvent(
                roomIndex: room.index, position: event.position, eventId: event.eventId.rawValue,
                sender: event.sender.rawValue, originServerTimestamp: event.originServerTimestamp, body: event.body)
        }
    }

    /// Adds one room row.
    package mutating func addRoom(index: Int, roomId: String, name: String, lastActivityMilliseconds: Int64?) {
        rooms.add(Int64(index))
        rooms.add(roomId)
        rooms.add(name)
        switch lastActivityMilliseconds {
        case .some(let milliseconds):
            rooms.add(1)
            rooms.add(milliseconds)
        case .none:
            rooms.add(0)
        }
    }

    /// Adds one event row.
    package mutating func addEvent(
        roomIndex: Int, position: Int, eventId: String, sender: String, originServerTimestamp: Int64, body: String
    ) {
        events.add(Int64(roomIndex))
        events.add(Int64(position))
        events.add(eventId)
        events.add(sender)
        events.add(originServerTimestamp)
        events.add(body)
    }

    /// The digest of everything added.
    package func finish() -> SyntheticTimelineDigest {
        SyntheticTimelineDigest(rooms: rooms.value, events: events.value)
    }
}

/// 64-bit FNV-1a with length-prefixed text fields.
private struct FNV1a: Sendable {
    /// The hash so far, starting at the FNV offset basis.
    private(set) var value: UInt64 = 0xCBF2_9CE4_8422_2325

    /// Adds a 64-bit integer, least significant byte first.
    mutating func add(_ number: Int64) {
        let bits = UInt64(bitPattern: number)
        stride(from: 0, to: 64, by: 8).forEach { shift in
            mix(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
        }
    }

    /// Adds a text field behind its byte length.
    mutating func add(_ text: String) {
        add(Int64(text.utf8.count))
        text.utf8.forEach { mix($0) }
    }

    /// Mixes one byte.
    private mutating func mix(_ byte: UInt8) {
        value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
    }
}

/// Why a timeline could not be specified or generated.
package enum SyntheticTimelineError: Error, Sendable, Equatable {
    /// A timeline has at least one room.
    case noRooms
    /// An event count is not negative.
    case negativeEventCount(Int)
    /// A timeline has at least one sender.
    case noSenders
    /// A room index outside `0..<count`.
    case roomIndexOutOfRange(Int, count: Int)
    /// A generated identifier failed the identifier grammar, which would be a bug in the generator.
    case invalidIdentifier(IdentifierError)
}
