import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Observation
import Testing

/// The departure a guest's left room shows when the remover's name is not stored yet (ES 1.4.7, DC 9.1; product rule
/// decided in run-17 I-GUEST): a server that lazy-loads members may deliver a removal before the remover's member event,
/// so the line names the remover by user ID until that member event is stored and then by its display name, read again
/// by the room's live standing at the commit that stores it, with no request of its own. A real account store written
/// through DC's room-state ingest (`PresentationStore`), frames run by hand.
@MainActor
@Suite(.scratchDirectory)
struct RoomDepartureLineTests {
    /// Alice removes the guest with "quiet please" while her member event is unknown: the standing is left, removed by
    /// Alice with that reason and no name. A later `leave` section carries her member event named "Hosty": the same
    /// model reads the removal again with the name "Hosty".
    @Test func departureLineNamesTheRemoverOnceItsMemberEventIsKnown() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!left:example.org")
        try await store.join(room, name: "Left")
        try await store.applyLeave(
            [
                try PresentationStore.event(
                    #"{"event_id":"$kick","type":"m.room.member","state_key":"@me:example.org","sender":"@alice:example.org","origin_server_ts":1700000000002,"content":{"membership":"leave","reason":"quiet please"}}"#,
                    in: room)
            ], in: room)
        let frames = TestFrames()
        let capabilities = LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1", "v1.2"]))))
        let model = RoomStandingModel(
            room: room, own: PresentationStore.me, capabilities: capabilities, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { model.standing != .notRead }
        let unnamed = model.standing
        let notified = NotificationCount()
        Self.observe(model, counting: notified)

        // Act
        try await store.applyLeave(
            [
                try PresentationStore.event(
                    #"{"event_id":"$alice","type":"m.room.member","state_key":"@alice:example.org","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{"membership":"join","displayname":"Hosty"}}"#,
                    in: room)
            ], in: room)
        await frames.run { notified.count > 0 }
        let named = model.standing
        await store.release()

        // Assert
        let removal = RoomDeparture.removed(by: PresentationStore.alice, reason: UserText("quiet please"))
        #expect(unnamed == .left(DepartureLine(departure: removal, removerName: nil)))
        #expect(named == .left(DepartureLine(departure: removal, removerName: UserText("Hosty"))))
    }

    /// A known ban and a public departure become different held-room facts from the same live query.
    @Test func standingReadsBanAndPublicReentryFromMembership() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let ban = try RoomId("!banned:example.org")
        let left = try RoomId("!departed:example.org")
        let rule = #"{"event_id":"$public","type":"m.room.join_rules","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{"join_rule":"public"}}"#
        try await store.join(ban, name: "Held history")
        try await store.join(left, name: "Public room", state: [rule])
        let frames = TestFrames()
        let capabilities = LiveCapabilities(.member)
        let banned = RoomStandingModel(
            room: ban, own: PresentationStore.me, capabilities: capabilities, reader: store.readers, feed: store.feed, scheduler: frames)
        let departed = RoomStandingModel(
            room: left, own: PresentationStore.me, capabilities: capabilities, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { banned.standing == .joined && departed.standing == .joined }

        // Act
        try await store.applyLeave([try PresentationStore.event(
            #"{"event_id":"$ban","type":"m.room.member","state_key":"@me:example.org","sender":"@alice:example.org","origin_server_ts":1700000000010,"content":{"membership":"ban"}}"#,
            in: ban)], in: ban)
        try await store.applyLeave([try PresentationStore.event(
            #"{"event_id":"$left","type":"m.room.member","state_key":"@me:example.org","sender":"@me:example.org","origin_server_ts":1700000000010,"content":{"membership":"leave"}}"#,
            in: left)], in: left)
        await frames.run { banned.standing != .joined && departed.standing != .joined }
        let results = (banned.standing, departed.standing)
        await store.release()

        // Assert
        #expect(results.0 == .banned)
        #expect(results.1 == .left(DepartureLine(departure: .left, removerName: nil), reentry: .rejoin))
    }

    /// Counts the next change notification of `model.standing` (an observation fires once).
    private static func observe(_ model: RoomStandingModel, counting notified: NotificationCount) {
        withObservationTracking {
            _ = model.standing
        } onChange: {
            notified.record()
        }
    }
}

/// Leave-section state writes.
extension PresentationStore {
    /// Applies `events` as the `state_after` delta of a `leave` section of `room` in one commit, as a sync does.
    func applyLeave(_ events: [Decoded<TimelineEvent>], in room: RoomId) async throws {
        let delta = RoomDelta(
            room: room, section: .leave, state: .after(StateBlock(events: events), scope: .delta),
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
