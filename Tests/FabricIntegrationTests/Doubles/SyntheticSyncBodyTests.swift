import FabricTestDoubles
import Foundation
import Testing

/// `SyntheticSyncBody`: seeded `/sync` bytes with tuwunel's section layout.
struct SyntheticSyncBodyTests {
    /// Equal specs give byte-identical bodies, and a different seed gives different bytes.
    @Test func equalSpecsGiveIdenticalBytesAndSeedsDiffer() throws {
        // Arrange
        let spec = try SyntheticSyncSpec(seed: 7, roomCount: 20, eventsPerRoom: 5)
        let otherSeed = try SyntheticSyncSpec(seed: 8, roomCount: 20, eventsPerRoom: 5)

        // Act
        let first = SyntheticSyncBody(spec)
        let second = SyntheticSyncBody(spec)
        let different = SyntheticSyncBody(otherSeed)

        // Assert
        #expect(first.bytes == second.bytes)
        #expect(first.bytes != different.bytes)
    }

    /// The body is valid JSON with the requested numbers of rooms, timeline events, to-device events and
    /// account data events, and the `next_batch` token.
    @Test func bodyParsesWithTheRequestedCounts() throws {
        // Arrange
        let spec = try SyntheticSyncSpec(
            seed: 3, roomCount: 12, eventsPerRoom: 4, toDeviceEventCount: 3, accountDataEventCount: 2,
            nextBatch: "s\"quoted\"42")
        let body = SyntheticSyncBody(spec)

        // Act
        let document = try #require(try JSONSerialization.jsonObject(with: body.data) as? [String: Any])
        let rooms = try #require((document["rooms"] as? [String: Any])?["join"] as? [String: [String: Any]])
        let timelineCounts = rooms.values.map { room in
            ((room["timeline"] as? [String: Any])?["events"] as? [Any])?.count
        }
        let toDevice = (document["to_device"] as? [String: Any])?["events"] as? [Any]
        let accountData = (document["account_data"] as? [String: Any])?["events"] as? [Any]

        // Assert
        #expect(document["next_batch"] as? String == "s\"quoted\"42")
        #expect(rooms.count == 12)
        #expect(timelineCounts == Array(repeating: 4, count: 12))
        #expect(toDevice?.count == 3)
        #expect(accountData?.count == 2)
    }

    /// By default `rooms` is written before the head sections, as tuwunel does; the head-first order puts
    /// them first.
    @Test func sectionOrderPlacesRoomsBeforeOrAfterTheHeadSections() throws {
        // Arrange
        let roomsFirst = SyntheticSyncBody(try SyntheticSyncSpec(seed: 1, roomCount: 2, eventsPerRoom: 1))
        let headFirst = SyntheticSyncBody(
            try SyntheticSyncSpec(seed: 1, roomCount: 2, eventsPerRoom: 1, sectionOrder: .headBeforeRooms))

        // Act
        let roomsFirstText = String(decoding: roomsFirst.bytes, as: UTF8.self)
        let headFirstText = String(decoding: headFirst.bytes, as: UTF8.self)

        // Assert
        let roomsBeforeHead =
            try #require(roomsFirstText.range(of: "\"rooms\"")?.lowerBound)
            < #require(roomsFirstText.range(of: "\"to_device\"")?.lowerBound)
        let headBeforeRooms =
            try #require(headFirstText.range(of: "\"to_device\"")?.lowerBound)
            < #require(headFirstText.range(of: "\"rooms\"")?.lowerBound)
        #expect(roomsBeforeHead)
        #expect(headBeforeRooms)
    }

    /// A negative count is refused with the offending value.
    @Test func negativeCountIsRefused() {
        // Arrange
        let roomCount = -1

        // Act
        let failure = #expect(throws: SyntheticSyncError.self) {
            try SyntheticSyncSpec(seed: 1, roomCount: roomCount, eventsPerRoom: 1)
        }

        // Assert
        #expect(failure == .negativeCount(-1))
    }

    /// A body with no rooms and no events is still a valid document.
    @Test func emptyBodyIsStillValidJSON() throws {
        // Arrange
        let spec = try SyntheticSyncSpec(seed: 1, roomCount: 0, eventsPerRoom: 0)

        // Act
        let document = try #require(
            try JSONSerialization.jsonObject(with: SyntheticSyncBody(spec).data) as? [String: Any])
        let join = (document["rooms"] as? [String: Any])?["join"] as? [String: Any]

        // Assert
        #expect(join?.count == 0)
        #expect(document["next_batch"] as? String == "s1")
    }
}
