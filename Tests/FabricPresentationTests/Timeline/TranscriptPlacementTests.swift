import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import Foundation
import Observation
import Testing

@testable import FabricPresentation
@testable import FabricSync

/// Where the timeline model places the status line and the echoes over a real account store (DESIGN C40, C45, C48): a
/// window of older history reserves no status line; an echo runs and takes its day's divider by the instant the model
/// first showed it, and names the account even when the window holds none of its rows.
@MainActor
@Suite(.scratchDirectory)
struct TranscriptPlacementTests {
    /// The room.
    static let room = try! RoomId("!placement:example.org")
    /// The instant of the account's message the echoes follow (14 November 2023, 22:15 UTC).
    static let mine: Int64 = 1_700_000_100_000

    /// In a room of 250 messages, the window at the live end reserves the status line on exactly its newest own
    /// message, while a window around the 20th message (older history, not at the live end) reserves it on none.
    @Test func statusLineIsReservedOnlyInAWindowAtTheLiveEnd() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Placement", members: [PresentationStore.alice])
        try await store.sync(
            (0..<250).map { index in
                TestMessage("$p\(index)", in: Self.room, from: index % 2 == 0 ? PresentationStore.me : PresentationStore.alice, body: "m\(index)",
                    at: Self.mine + Int64(index) * 1_000)
            })
        let frames = TestFrames()

        // Act
        let live = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        let older = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main, anchor: .around(try EventId("$p20")))
        await frames.run { live.statistics.applications >= 1 && older.statistics.applications >= 1 }
        let reservedLive = live.rows.filter { $0.placement.statusLine == .reserved }.map(\.id)
        let reservedOlder = older.rows.filter { $0.placement.statusLine == .reserved }
        let focused = TimelineRowID.item(.event(try EventId("$p20")))
        let newestOwn = TimelineRowID.item(.event(try EventId("$p248")))

        // Assert
        #expect(!older.reachesLiveEnd)
        #expect(older.rows.contains { $0.id == focused })
        #expect(reservedLive == [newestOwn])
        #expect(reservedOlder.isEmpty)
        await store.release()
    }

    /// An echo shown 60 s after the account's message continues its run under no new divider and carries that time;
    /// one shown the next day starts a run under the new day's divider, as its placed event will.
    @Test func echoRunsAndDatesByTheTimeTheModelFirstShowedIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Placement", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$mine", in: Self.room, from: PresentationStore.me, body: "before", at: Self.mine)])
        let echoes = OneEcho(room: Self.room)
        let frames = TestFrames()
        let soon = store.timelineContext(frames: frames, echoes: echoes, clock: FixedEchoClock(ServerInstant(milliseconds: Self.mine + 60_000)))
        let nextDay = store.timelineContext(frames: frames, echoes: echoes, clock: FixedEchoClock(ServerInstant(milliseconds: Self.mine + 86_400_000)))

        // Act
        let sameRun = TimelineModel(context: soon, room: Self.room, thread: .main)
        let laterDay = TimelineModel(context: nextDay, room: Self.room, thread: .main)
        await frames.run { !sameRun.echoes.isEmpty && !laterDay.echoes.isEmpty && sameRun.statistics.applications >= 1 && laterDay.statistics.applications >= 1 }
        let soonTail = Array(sameRun.rows.suffix(2))
        let laterTail = Array(laterDay.rows.suffix(3))
        let mineHeader = try #require(Self.header(of: soonTail[0]))

        // Assert
        #expect(soonTail.map(\.id) == [.item(.event(try EventId("$mine"))), .item(.outgoing(echoes.transaction))])
        #expect(soonTail.map(\.placement.run) == [.first, .continuation])
        #expect(Self.stamp(of: soonTail[1])?.instant == ServerInstant(milliseconds: Self.mine + 60_000))
        #expect(Self.stamp(of: soonTail[1])?.time == mineHeader.formattedLater(by: 60))
        #expect(soonTail[1].placement.ownSender == OwnSender(user: PresentationStore.me, label: mineHeader.senderLabel))
        #expect(
            laterTail.map(\.id) == [
                .item(.event(try EventId("$mine"))), .daySeparator(try DayStamp(year: 2023, month: 11, day: 15), before: .outgoing(echoes.transaction)),
                .item(.outgoing(echoes.transaction)),
            ])
        #expect(laterTail[2].placement.run == .first)
        await store.release()
    }

    /// Only an echo on its way takes the clock's time when the model first finds it; one first found failed, blocked or
    /// sent was sent before the timeline opened, at a time the store does not record, so it is not dated today.
    @Test func onlyAnEchoOnItsWayIsStampedWhenFirstFound() throws {
        // Arrange
        let phases: [OutgoingPhase] = [
            .queued, .waiting(.keyShares), .uploading(done: 1, total: 2), .sending, .sent(try EventId("$sent")), .blocked(.trustPolicy), .failed(.noAnswer),
        ]

        // Act
        let stamped = phases.map(TimelineModel.isOnItsWay)

        // Assert
        #expect(stamped == [true, true, true, true, false, false, false])
    }

    /// In a window that holds none of the account's rows, an echo still names the account's user, so its avatar takes
    /// the account's colour and its name row the account's name, not "You".
    @Test func echoNamesTheAccountWhenTheWindowHoldsNoneOfItsRows() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Placement", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$theirs", in: Self.room, from: PresentationStore.alice, body: "hello", at: Self.mine)])
        let echoes = OneEcho(room: Self.room)
        let frames = TestFrames()

        // Act
        let model = TimelineModel(
            context: store.timelineContext(frames: frames, echoes: echoes, clock: FixedEchoClock(ServerInstant(milliseconds: Self.mine + 60_000))), room: Self.room,
            thread: .main)
        await frames.run { !model.echoes.isEmpty && model.statistics.applications >= 1 }
        let echo = try #require(model.rows.last)

        // Assert
        #expect(echo.id == .item(.outgoing(echoes.transaction)))
        #expect(echo.placement.ownSender?.user == PresentationStore.me)
        #expect(echo.placement.run == .first)
        await store.release()
    }

    /// The timeline's intro reads the room's one statement about encryption once the timeline says its rows are shown:
    /// a room whose state holds `m.room.encryption` is encrypted, one without it is not, and neither is one-to-one.
    @Test func introStatesTheRoomsEncryptionOnceTheRowsShow() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let plain = try RoomId("!plain:example.org")
        let sealed = try RoomId("!sealed:example.org")
        try await store.join(plain, name: "Plain", members: [PresentationStore.alice])
        try await store.join(
            sealed, name: "Sealed", members: [PresentationStore.alice],
            state: [
                #"{"event_id":"$sealed-encryption","type":"m.room.encryption","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#
            ])
        let frames = TestFrames()
        let plainModel = TimelineModel(context: store.timelineContext(frames: frames), room: plain, thread: .main)
        let sealedModel = TimelineModel(context: store.timelineContext(frames: frames), room: sealed, thread: .main)

        // Act
        plainModel.rowsShown()
        sealedModel.rowsShown()
        let plainIntro = await Self.known(plainModel)
        let sealedIntro = await Self.known(sealedModel)

        // Assert
        #expect(plainIntro?.encryption == .notEncrypted)
        #expect(sealedIntro?.encryption == .encrypted)
        #expect(plainIntro?.direct == false)
        #expect(plainIntro?.title == .plain(UserText("Plain")))
        await store.release()
    }

    /// The intro `model` shows once it is known, waiting on its observation.
    static func known(_ model: TimelineModel) async -> TranscriptIntro? {
        while true {
            if case .known(let intro)? = model.intro?.state {
                return intro
            }
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = model.intro?.state
                } onChange: {
                    resume.resume()
                }
            }
        }
    }

    /// The header of a message row.
    static func header(of item: TimelineItem) -> EventHeader? {
        if case .message(let message) = item.content { message.header } else { nil }
    }

    /// The stamp of an echo row.
    static func stamp(of item: TimelineItem) -> EchoStamp? {
        if case .outgoing(let echo) = item.content { echo.stamp } else { nil }
    }
}

extension EventHeader {
    /// The time `seconds` after this header's, as the test contexts' formatter (UTC, POSIX) shows it.
    func formattedLater(by seconds: Int64) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")).time(of: timestamp.advanced(by: .seconds(seconds)))
    }
}

/// An outgoing repository stand-in holding one queued text message in its room.
struct OneEcho: EchoSource {
    /// The room.
    let room: RoomId
    /// The message's transaction.
    let transaction = try! TransactionId("placement-echo")

    /// The message, in its room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        let send = SendRoomEventCommand(room: room, transaction: transaction, eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "after"])
        return [OutgoingItem(submitted: send, source: .submitted)]
    }
}
