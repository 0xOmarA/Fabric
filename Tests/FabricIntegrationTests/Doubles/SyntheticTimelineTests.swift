import FabricCore
import FabricStore
import FabricTestDoubles
import Foundation
import Testing

/// `SyntheticTimeline` and its seeding into a real account store (DC 17, ES 1.10).
struct SyntheticTimelineTests {
    /// Two stores seeded from one spec hold the same 2,000 rooms and the same messages, row for row, and
    /// what they hold is exactly what the plan says; a different seed changes the content.
    @Test func syntheticTimelineSeedsTwoThousandRoomsDeterministically() async throws {
        // Arrange
        let timeline = SyntheticTimeline(try SyntheticTimelineSpec(seed: 42, roomCount: 2_000, eventsPerRoom: 5))
        let reseeded = SyntheticTimeline(try SyntheticTimelineSpec(seed: 43, roomCount: 2_000, eventsPerRoom: 5))
        let first = try SeededStore.make()
        let second = try SeededStore.make()
        let other = try SeededStore.make()
        defer { [first, second, other].forEach { $0.remove() } }

        // Act
        let firstSeeded = try await SyntheticTimelineSeeder(timeline).seedFreshRoot(
            at: first.folder, account: first.account)
        let secondSeeded = try await SyntheticTimelineSeeder(timeline)
            .seedFreshRoot(at: second.folder, account: second.account)
        _ = try await SyntheticTimelineSeeder(reseeded).seedFreshRoot(at: other.folder, account: other.account)
        let plan = try timeline.digest()
        let firstStored = try await SyntheticTimelineSeeder.digest(of: first.readers(for: firstSeeded.store))
        let secondStored = try await SyntheticTimelineSeeder.digest(of: second.readers(for: secondSeeded.store))
        let otherStored = try await SyntheticTimelineSeeder.digest(of: other.readers(for: other.location))

        // Assert
        #expect(firstSeeded.report == SeedingReport(rooms: 2_000, events: 10_000, commits: 8))
        #expect(secondSeeded.report == firstSeeded.report)
        #expect(firstStored == plan)
        #expect(secondStored == plan)
        #expect(otherStored != plan)
        #expect(otherStored.rooms != plan.rooms)
    }

    /// A room is a pure function of the spec and its index: asking for it out of order, or twice, gives the
    /// same room, and its identifiers and timestamps follow the spec.
    @Test func roomsAreRandomAccessAndRepeatable() throws {
        // Arrange
        let timeline = SyntheticTimeline(
            try SyntheticTimelineSpec(seed: 5, roomCount: 100, eventsPerRoom: 6, senderCount: 3))

        // Act
        let late = try timeline.room(at: 99)
        let early = try timeline.room(at: 0)
        let lateAgain = try timeline.room(at: 99)

        // Assert
        #expect(late == lateAgain)
        #expect(late.roomId != early.roomId)
        #expect(late.name == "Room 99")
        #expect(late.events.map(\.position) == [0, 1, 2, 3, 4, 5])
        #expect(late.events.map(\.sender.rawValue) == (0..<6).map { "@sender\($0 % 3):synthetic.test" })
        #expect(late.events.map(\.originServerTimestamp) == late.events.map(\.originServerTimestamp).sorted())
        #expect(late.lastActivityMilliseconds == late.events.last?.originServerTimestamp)
    }

    /// Every room ID and event ID of a timeline is distinct.
    @Test func identifiersAreUniqueAcrossTheTimeline() throws {
        // Arrange
        let timeline = SyntheticTimeline(try SyntheticTimelineSpec(seed: 9, roomCount: 300, eventsPerRoom: 4))

        // Act
        let rooms = try (0..<300).map { try timeline.room(at: $0) }
        let roomIds = Set(rooms.map(\.roomId.rawValue))
        let eventIds = Set(rooms.flatMap { $0.events.map(\.eventId.rawValue) })

        // Assert
        #expect(roomIds.count == 300)
        #expect(eventIds.count == 1_200)
    }

    /// A room without messages has no last activity, and a room index outside the timeline is refused.
    @Test func emptyRoomHasNoActivityAndOutOfRangeIndexIsRefused() throws {
        // Arrange
        let timeline = SyntheticTimeline(try SyntheticTimelineSpec(seed: 1, roomCount: 3, eventsPerRoom: 0))

        // Act
        let room = try timeline.room(at: 2)
        let failure = #expect(throws: SyntheticTimelineError.self) { try timeline.room(at: 3) }

        // Assert
        #expect(room.events.isEmpty)
        #expect(room.lastActivityMilliseconds == nil)
        #expect(failure == .roomIndexOutOfRange(3, count: 3))
    }

    /// Specs without rooms or senders, or with a negative event count, are refused.
    @Test func invalidSpecsAreRefused() {
        // Arrange
        let seed: UInt64 = 1

        // Act
        let noRooms = #expect(throws: SyntheticTimelineError.self) {
            try SyntheticTimelineSpec(seed: seed, roomCount: 0, eventsPerRoom: 1)
        }
        let negative = #expect(throws: SyntheticTimelineError.self) {
            try SyntheticTimelineSpec(seed: seed, roomCount: 1, eventsPerRoom: -2)
        }
        let noSenders = #expect(throws: SyntheticTimelineError.self) {
            try SyntheticTimelineSpec(seed: seed, roomCount: 1, eventsPerRoom: 1, senderCount: 0)
        }

        // Assert
        #expect(noRooms == .noRooms)
        #expect(negative == .negativeEventCount(-2))
        #expect(noSenders == .noSenders)
    }

    /// A batch size of zero is refused, and a small batch size commits more often with the same content.
    @Test func batchSizeControlsCommitsNotContent() async throws {
        // Arrange
        let timeline = SyntheticTimeline(try SyntheticTimelineSpec(seed: 2, roomCount: 10, eventsPerRoom: 2))
        let store = try SeededStore.make()
        defer { store.remove() }

        // Act
        let zero = #expect(throws: SyntheticSeedingError.self) { try RoomBatchSize(0) }
        let seeded = try await SyntheticTimelineSeeder(timeline, roomsPerTransaction: RoomBatchSize(3))
            .seedFreshRoot(at: store.folder, account: store.account)
        let stored = try await SyntheticTimelineSeeder.digest(of: store.readers(for: seeded.store))

        // Assert
        #expect(zero == .batchSizeNotPositive(0))
        #expect(seeded.report == SeedingReport(rooms: 10, events: 20, commits: 4))
        #expect(stored == (try timeline.digest()))
    }
}

/// A folder to seed into and the account and sealing key a reader of it needs.
private struct SeededStore {
    /// The data root to seed into; it does not exist until seeding creates the store under it.
    let folder: URL
    /// The account the store belongs to.
    let account: AccountKey
    /// The location the store will have.
    let location: StoreLocation

    /// A new folder name and a fixed account.
    static func make() throws -> SeededStore {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "fabric-doubles-\(UUID().uuidString)", directoryHint: .isDirectory)
        let account = try AccountKey("00000000000000000000000000000002")
        return SeededStore(
            folder: folder, account: account, location: StoreLocation(root: FabricPaths(root: folder), account: account)
        )
    }

    /// A reader pool on the seeded store, unsealing with the key that seeding used.
    func readers(for store: StoreLocation) throws -> ReaderPool {
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 1)
        return try ReaderPool(
            store: store, connections: ReaderCount(1), profile: .host,
            sealing: secrets.sealingKeyProvider(for: .sealingKey))
    }

    /// Deletes the folder.
    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}
