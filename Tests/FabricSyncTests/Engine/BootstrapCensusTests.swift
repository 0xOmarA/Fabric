import FabricCore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The bootstrap's response cursor meters in the census of its parts (backbone 6.4, CR-W13-70): `BootstrapJob` builds
/// each chunk's `SegmentCursor` over `SyncEngineParts.census`, the process's. A chunk's to-device section is ignored
/// (DC 6.5; D1, C55: only the stream's `since` acknowledges to-device events), so the cursor discards the head and its
/// meter never holds an event of a chunk.
@Suite(.scratchDirectory)
struct BootstrapCensusTests {
    /// The cursor's meter.
    private static let portions = CensusName("sync.toDevicePortions")

    /// A chunk whose response carries two to-device events is applied, room done, with its cursor's meter made in the
    /// parts' census: the meter is there, read zero, and never held either event, since the chunk discards its head.
    @Test func bootstrapChunkMetersItsCursorInThePartsCensusAndHoldsNoneOfItsToDeviceEvents() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [Self.skeletonRoom()])))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in SyntheticSync.room(room, state: Self.state(of: room), timeline: []) }
        local.server.answerChunks(withToDevice: [Self.dummy, Self.dummy])
        let census = ResourceCensus.standalone()

        // Act
        let report = try await BootstrapJob(parts: local.parts(census: census), stop: SyncStopSwitch()).drain()
        let applied = census.snapshot()

        // Assert
        #expect(report.rooms == 1)
        #expect(applied.counts[.heldBytes(Self.portions)] == 0)
        #expect(applied.peak(of: Self.portions) == 0)
        #expect(applied[.heldImbalances(Self.portions)] == 0)
    }

    /// The bootstrapped room.
    private static let room = "!census:example.org"

    /// A to-device event of another user's device.
    private static let dummy = #"{"type":"m.dummy","sender":"@bob:example.org","content":{}}"#

    /// The skeleton's member of `rooms.join`: the room with its state and no timeline.
    private static func skeletonRoom() -> String {
        SyntheticSync.room(room, state: state(of: room), timeline: [])
    }

    /// The state of a room the account's user created and joined.
    private static func state(of room: String) -> [String] {
        SyntheticSync.baseState(room: room, creator: LocalEngine.me.rawValue, encrypted: false)
            + [SyntheticSync.ownJoin(of: room, user: LocalEngine.me.rawValue)]
    }
}
