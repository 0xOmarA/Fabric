internal import FabricTestTime
package import Foundation

/// The bytes of a `/sync` response built from a seed, for parser, pipeline and benchmark tests.
///
/// The body has the section layout tuwunel produces (backbone F21, DC D21): `rooms` is serialised before the
/// head sections (`account_data`, `to_device`, `device_lists`, the key counts) unless the spec asks for the
/// head first, so a reader that must apply the head sections first has something to reorder. Two bodies from
/// equal specs are byte-identical.
///
/// ```swift
/// let spec = try SyntheticSyncSpec(seed: 7, roomCount: 50, eventsPerRoom: 4)
/// let body = SyntheticSyncBody(spec).bytes
/// ```
package struct SyntheticSyncBody: Sendable, Equatable {
    /// What the body was built from.
    package let spec: SyntheticSyncSpec
    /// The UTF-8 JSON document.
    package let bytes: [UInt8]

    /// Builds the body of `spec`.
    package init(_ spec: SyntheticSyncSpec) {
        self.spec = spec
        bytes = SyntheticSyncWriter(spec).document()
    }

    /// The same bytes as `Data`.
    package var data: Data { Data(bytes) }
}

/// The shape of a synthetic `/sync` body.
package struct SyntheticSyncSpec: Sendable, Equatable {
    /// Fixes every identifier, timestamp and message.
    package let seed: UInt64
    /// Joined rooms in the body.
    package let roomCount: Int
    /// Timeline events in each room.
    package let eventsPerRoom: Int
    /// Events in the `to_device` section.
    package let toDeviceEventCount: Int
    /// Events in the global `account_data` section.
    package let accountDataEventCount: Int
    /// The `next_batch` token.
    package let nextBatch: String
    /// Where the `rooms` section sits relative to the head sections.
    package let sectionOrder: SyncSectionOrder

    /// A validated spec; counts are not negative.
    package init(
        seed: UInt64, roomCount: Int, eventsPerRoom: Int, toDeviceEventCount: Int = 0,
        accountDataEventCount: Int = 0, nextBatch: String = "s1", sectionOrder: SyncSectionOrder = .roomsBeforeHead
    ) throws(SyntheticSyncError) {
        let counts = [roomCount, eventsPerRoom, toDeviceEventCount, accountDataEventCount]
        if let negative = counts.first(where: { $0 < 0 }) {
            throw .negativeCount(negative)
        }
        self.seed = seed
        self.roomCount = roomCount
        self.eventsPerRoom = eventsPerRoom
        self.toDeviceEventCount = toDeviceEventCount
        self.accountDataEventCount = accountDataEventCount
        self.nextBatch = nextBatch
        self.sectionOrder = sectionOrder
    }
}

/// Where a synthetic body puts its `rooms` section.
package enum SyncSectionOrder: Sendable, Equatable {
    /// `rooms` comes first, as tuwunel serialises it.
    case roomsBeforeHead
    /// The head sections come first, as a client that reorders would produce.
    case headBeforeRooms
}

/// Writes the JSON of a spec.
private struct SyntheticSyncWriter {
    /// What to write.
    let spec: SyntheticSyncSpec

    /// A writer for `spec`.
    init(_ spec: SyntheticSyncSpec) {
        self.spec = spec
    }

    /// The whole document.
    func document() -> [UInt8] {
        let sections = [roomsSection(), headSections()]
        let ordered =
            switch spec.sectionOrder {
            case .roomsBeforeHead: sections
            case .headBeforeRooms: Array(sections.reversed())
            }
        let members = ["\"next_batch\":\(SyntheticContent.quoted(spec.nextBatch))"] + ordered
        return Array("{\(members.joined(separator: ","))}".utf8)
    }

    /// `"rooms":{"join":{...}}`.
    private func roomsSection() -> String {
        var generator = SplitMix64(mixing: spec.seed)
        let rooms = (0..<spec.roomCount).map { index in
            roomEntry(index: index, generator: &generator)
        }
        return "\"rooms\":{\"join\":{\(rooms.joined(separator: ","))}}"
    }

    /// One room: its create event as state, its timeline, and empty ephemeral and account data.
    private func roomEntry(index: Int, generator: inout SplitMix64) -> String {
        let roomId = SyntheticContent.roomId(&generator)
        let state = SyntheticEventText.stateEvent(
            type: "m.room.create", content: "{\"room_version\":\"11\"}", generator: &generator)
        let events = (0..<spec.eventsPerRoom).map { position in
            SyntheticEventText.message(generator: &generator, senderIndex: position % 5, position: position)
        }
        return """
            "\(roomId)":{"state":{"events":[\(state)]},"timeline":{"events":[\(events.joined(separator: ","))],\
            "limited":false,"prev_batch":"p\(index)"},"ephemeral":{"events":[]},"account_data":{"events":[]},\
            "unread_notifications":{"highlight_count":0,"notification_count":0}}
            """
    }

    /// The sections that are not `rooms`.
    private func headSections() -> String {
        var generator = SplitMix64(mixing: spec.seed ^ 0xA5A5_A5A5_A5A5_A5A5)
        let accountData = (0..<spec.accountDataEventCount).map { index in
            "{\"type\":\"org.synthetic.setting\(index)\",\"content\":{\"value\":\(generator.next() % 1000)}}"
        }
        let toDevice = (0..<spec.toDeviceEventCount).map { index in
            "{\"type\":\"org.synthetic.note\",\"sender\":\"\(SyntheticContent.userId(index: index % 5))\","
                + "\"content\":{\"n\":\(generator.next() % 1000)}}"
        }
        return """
            "account_data":{"events":[\(accountData.joined(separator: ","))]},\
            "to_device":{"events":[\(toDevice.joined(separator: ","))]},\
            "device_lists":{"changed":[],"left":[]},\
            "device_one_time_keys_count":{"signed_curve25519":50}
            """
    }
}

/// Event JSON of the synthetic bodies.
private enum SyntheticEventText {
    /// The timestamp of the first event of every body, a fixed instant so bodies never depend on the clock.
    static let epochMilliseconds: Int64 = 1_760_000_000_000

    /// A text message event.
    static func message(generator: inout SplitMix64, senderIndex: Int, position: Int) -> String {
        let eventId = SyntheticContent.eventId(&generator)
        let body = SyntheticContent.messageBody(&generator)
        let timestamp = epochMilliseconds + Int64(position) * 1_000
        return "{\"type\":\"m.room.message\",\"event_id\":\"\(eventId)\","
            + "\"sender\":\"\(SyntheticContent.userId(index: senderIndex))\",\"origin_server_ts\":\(timestamp),"
            + "\"content\":{\"msgtype\":\"m.text\",\"body\":\"\(body)\"},\"unsigned\":{\"age\":\(position)}}"
    }

    /// A state event with an empty state key.
    static func stateEvent(type: String, content: String, generator: inout SplitMix64) -> String {
        let eventId = SyntheticContent.eventId(&generator)
        return "{\"type\":\"\(type)\",\"state_key\":\"\",\"event_id\":\"\(eventId)\","
            + "\"sender\":\"\(SyntheticContent.userId(index: 0))\",\"origin_server_ts\":\(epochMilliseconds),"
            + "\"content\":\(content)}"
    }
}

/// Why a spec was refused.
package enum SyntheticSyncError: Error, Sendable, Equatable {
    /// Counts are not negative.
    case negativeCount(Int)
}
