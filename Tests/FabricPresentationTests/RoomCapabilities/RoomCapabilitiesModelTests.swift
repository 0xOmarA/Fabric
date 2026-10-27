import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Observation
import Synchronization
import Testing

/// The live per-room capabilities read (DC 9.7, the W2.6 repair) over a real account store: a power-level change shows
/// at the commit that carries it, and other state leaves the value and its observers alone.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct RoomCapabilitiesModelTests {
    /// A member at 0 may not kick; the commit that raises them to 50 lets them kick a member at 0, read again at the
    /// next application of the query.
    @Test func aPromotionShowsAtTheCommitThatCarriesIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!power:example.org")
        try await store.join(room, name: "Power", members: [PresentationStore.alice, PresentationStore.bob])
        let frames = TestFrames()
        let model = RoomCapabilitiesModel(room: room, own: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { model.statistics.applications == 1 }
        let before = model.current.kick(PresentationStore.bob)

        // Act
        try await store.applyState([try PowerLevelsState.raising(PresentationStore.me, to: 50, in: room)], in: room)
        await frames.run { model.statistics.applications == 2 }
        let after = model.current.kick(PresentationStore.bob)
        await store.release()

        // Assert
        #expect(before == .denied(.belowLevel(RequiredLevel(source: .kick, level: 50))))
        #expect(after == .allowed)
    }

    /// A topic change re-reads the room's rows but parses nothing again and notifies no observer; a commit in another
    /// room starts no read at all; a new power-levels event notifies.
    @Test func otherStateLeavesTheValueAndItsObserversAlone() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!power:example.org")
        let elsewhere = try RoomId("!elsewhere:example.org")
        try await store.join(room, name: "Power", members: [PresentationStore.alice, PresentationStore.bob])
        let frames = TestFrames()
        let model = RoomCapabilitiesModel(room: room, own: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { model.statistics.applications == 1 }
        let notified = NotificationCount()
        Self.observe(model, counting: notified)

        // Act
        try await store.applyState([try PowerLevelsState.topic("Second", in: room)], in: room)
        await frames.run { model.statistics.applications == 2 }
        let afterTopic = notified.count
        let parsedAfterTopic = model.powerComputations
        let readsBeforeElsewhere = model.statistics.readsStarted
        try await store.join(elsewhere, name: "Elsewhere")
        await frames.nextRequest()
        frames.tick()
        let readsAfterElsewhere = model.statistics.readsStarted
        try await store.applyState([try PowerLevelsState.raising(PresentationStore.me, to: 50, in: room)], in: room)
        await frames.run { model.statistics.applications == 3 }
        let afterPromotion = notified.count
        await store.release()

        // Assert
        #expect(afterTopic == 0)
        #expect(parsedAfterTopic == 1)
        #expect(readsAfterElsewhere == readsBeforeElsewhere)
        #expect(afterPromotion == 1)
        #expect(model.powerComputations == 2)
    }

    /// Counts the next change notification of `model.current` (an observation fires once).
    private static func observe(_ model: RoomCapabilitiesModel, counting notified: NotificationCount) {
        withObservationTracking {
            _ = model.current
        } onChange: {
            notified.record()
        }
    }
}

/// The number of change notifications an observation delivered.
final class NotificationCount: Sendable {
    /// The count.
    private let stored = Mutex(0)

    /// No notifications yet.
    init() {}

    /// The notifications so far.
    var count: Int {
        stored.withLock { $0 }
    }

    /// Records one notification.
    func record() {
        stored.withLock { $0 += 1 }
    }
}

/// State events the capabilities tests commit.
enum PowerLevelsState {
    /// Power levels giving `user` the level `level`.
    static func raising(_ user: UserId, to level: Int, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try PresentationStore.event(
            #"{"event_id":"$power-\#(level)","type":"m.room.power_levels","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{"users":{"@alice:example.org":100,"\#(user.rawValue)":\#(level)}}}"#,
            in: room)
    }

    /// A topic.
    static func topic(_ topic: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try PresentationStore.event(
            #"{"event_id":"$topic-\#(topic)","type":"m.room.topic","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{"topic":"\#(topic)"}}"#,
            in: room)
    }
}

/// Incremental state writes.
extension PresentationStore {
    /// Applies `events` as an incremental `state_after` delta of the joined `room` in one commit, as a sync does.
    func applyState(_ events: [Decoded<TimelineEvent>], in room: RoomId) async throws {
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: events), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}
