import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Observation
import Testing

/// Jump to date through the app's production composition against tuwunel (DC 9.9, `room_event_by_timestamp.yaml`;
/// owner decision 15): the production `TimelineModel` over the signed-in account's surface (its `LeasePagination`,
/// loaders and feed, as `AccountSession` composes a timeline), offered by capabilities built from the server facts the
/// owner's refresh stored, as `AccountSession` builds them. The model turns the chosen day into the start of that day in
/// its formatter's calendar, asks the server for the first event after it, and the window re-anchors on the message
/// it lands on: the first read around it, after the answer, shows it and settles the focus. The oracle is what tuwunel stamped the messages with and what the proxy saw.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct JumpToDateCompositionTests {
    /// Alice sends three messages; a jump forward to the day of the last one asks `/timestamp_to_event` for the start of
    /// that day (UTC) once, lands on the day's first message, and the window shows it, re-anchored around it.
    @Test func jumpToDateOpensTheTranscriptAtThatDay() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a61-jump-day"), user: "alice") { scenario in
            // Arrange
            let room = try await DayRoom.create(in: scenario)
            var sent: [SentMessage] = []
            for index in 0..<3 {
                sent.append(try await DayRoom.send("day \(index)", to: room, in: scenario))
            }
            let capabilities = try await DayRoom.capabilitiesFromStoredFacts(of: scenario.surface)
            let frames = DayFrames()
            let model = TimelineModel(context: DayRoom.context(of: scenario.surface, capabilities: capabilities, frames: frames), room: room, thread: .main)
            let newest = sent[sent.count - 1]
            await frames.run { DayRoom.events(of: model).contains(newest.event) }
            let day = Date(timeIntervalSince1970: Double(newest.timestamp) / 1_000)
            let startOfDay = Int64(DayRoom.calendar.startOfDay(for: day).timeIntervalSince1970 * 1_000)
            let expected = sent.first { $0.timestamp >= startOfDay }?.event
            let mark = try await scenario.proxy.logMark()

            // Act
            model.focus(at: day, direction: .forward)
            await untilObservedJump { DayRoom.answered(model.dateJump) }
            let appliedAtAnswer = model.statistics.applications
            if case .landed = model.dateJump {
                await frames.run { model.statistics.applications > appliedAtAnswer }
            }
            let lookups = try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/timestamp_to_event") }

            // Assert
            #expect(TimelineModel.offersJumpToDate(capabilities.current))
            #expect(expected != nil)
            #expect(model.dateJump == expected.map(DateJump.landed))
            #expect(model.focus == expected.map(EventFocus.placed))
            #expect(model.anchor == expected.map(TimelineAnchor.around))
            #expect(expected.map { DayRoom.events(of: model).contains($0) } == true)
            #expect(lookups.map(\.query) == [["ts": String(startOfDay), "dir": "f"]])
        }
    }
}

/// The room, the composition and the reads of the jump-to-date capability test.
@MainActor
private enum DayRoom {
    /// The calendar the model's formatter uses, so the test computes the same start of day.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar
    }()

    /// A private room the scenario's user creates.
    static func create(in scenario: AppSurfaceScenario) async throws -> RoomId {
        let text = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["preset": "private_chat", "name": "jump to a day"]),
            as: scenario.user
        ).requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Sends `body` to `room` as the scenario's user, and reads back the timestamp tuwunel stamped it with.
    static func send(_ body: String, to room: RoomId, in scenario: AppSurfaceScenario) async throws -> SentMessage {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/\(UUID().uuidString)"
        let sent = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: path, body: ["msgtype": "m.text", "body": .string(body)]), as: scenario.user
        ).requiring(status: 200..<300, path: "send").document().root.decode(String.self, at: "event_id")
        let event = try EventId(sent)
        let read = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(event.rawValue)"), as: scenario.user
        ).requiring(status: 200..<300, path: "event")
        return SentMessage(event: event, timestamp: try read.document().root.decode(Int64.self, at: "origin_server_ts"))
    }

    /// The capabilities `AccountSession` builds: the account's access and the versions of the server facts stored by the
    /// owner's refresh, read once they are recorded (woken by the feed's `serverFacts` marks, subscribed before the
    /// first read so none is missed).
    static func capabilitiesFromStoredFacts(of surface: AccountSurface) async throws -> LiveCapabilities {
        let subscription = surface.feed.subscribe([.serverFacts])
        var stored = try await storedFacts(of: surface)
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while case .neverRecorded = stored, await wakeups.next() != nil {
            _ = subscription.drain()
            stored = try await storedFacts(of: surface)
        }
        return LiveCapabilities(AccountCapabilities(access: surface.account.access, versions: stored.values.versions))
    }

    /// The server facts the store holds.
    private static func storedFacts(of surface: AccountSurface) async throws -> StoredServerFacts {
        try await surface.readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
    }

    /// The timeline context `SessionServices.context(for:capabilities:)` composes, with a UTC formatter and the test's
    /// frames.
    static func context(of surface: AccountSurface, capabilities: LiveCapabilities, frames: DayFrames) -> TimelineContext {
        TimelineContext(
            account: surface.key, ownUser: surface.account.userId, ownDevice: surface.account.deviceId, reader: surface.readers, feed: surface.feed,
            scheduler: frames, pagination: surface.pagination, events: surface.events, echoes: surface.echoes, freshness: FreshnessBoard(),
            warm: WarmTimelines(), formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")), capabilities: capabilities)
    }

    /// The events of the model's rows, in order.
    static func events(of model: TimelineModel) -> [EventId] {
        model.rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
    }

    /// Whether a jump has its answer.
    static func answered(_ jump: DateJump) -> Bool {
        switch jump {
        case .idle, .resolving: false
        case .landed, .outsideRange, .noEventInDirection, .waitingForOwner, .failed, .notOffered: true
        }
    }
}

/// A message the test sent and the timestamp tuwunel gave it.
private struct SentMessage: Sendable {
    /// The event.
    let event: EventId
    /// Its `origin_server_ts`.
    let timestamp: Int64
}

/// Suspends until `done` holds, woken by the model's observation of what `done` reads.
@MainActor
private func untilObservedJump(_ done: @escaping @MainActor () -> Bool) async {
    while !done(), !Task.isCancelled {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = done()
            } onChange: {
                continuation.resume()
            }
        }
    }
}

/// A frame scheduler the test drives: a frame runs as soon as a client asked for one, so the test waits on the model's
/// own requests, never on a clock.
@MainActor
private final class DayFrames: FrameScheduling {
    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0
    /// The test waiting for a request.
    private var waiter: CheckedContinuation<Void, Never>?

    /// A scheduler with no requests.
    init() {}

    /// Records the request once per frame and wakes the waiting test.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        waiter?.resume()
        waiter = nil
    }

    /// Runs frames as clients ask for them until `done` holds after a frame, or the test is cancelled.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            if pending.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { waiter = $0 }
                } onCancel: {
                    Task { @MainActor in self.wake() }
                }
            }
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
        }
    }

    /// Wakes the waiting test.
    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}
