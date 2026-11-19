import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A second account sending in clear into an encrypted room, against tuwunel (hostile input audit A1; the lead's
/// decision of 2026-11-16): Bob's clear message from before Alice turned encryption on carries no mark; his clear
/// message after it carries "Not encrypted" in the timeline and in what a connected program's events read of it. The
/// server accepts both: only Fabric's mark tells the second apart from an encrypted message.
@Suite(.serialized, .scratchDirectory)
struct ClearInEncryptedRoomIntegrationTests {
    /// Bob sends "before" in clear, Alice turns encryption on, Bob sends "after" in clear; Alice's sync stores all three.
    @Test func aClearMessageAfterEncryptionIsMarkedAndOneBeforeIsNot() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "clear into encrypted")
            let before = try await Self.sendClear(["msgtype": "m.text", "body": "before"], in: room, fixture: fixture)
            _ = try await fixture.net.server.request(
                RawAdminRequest(
                    method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/",
                    body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                as: fixture.net.alice
            ).requiring(status: 200..<300, path: "state")
            let after = try await Self.sendClear(["msgtype": "m.text", "body": "wire it now"], in: room, fixture: fixture)
            try await fixture.syncer.sync(limit: 20)

            // Act
            let marks = try await Self.observeMarks(fixture: fixture, room: room, events: [before, after])
            let account = fixture.net.account
            let program = try await fixture.read { snapshot throws(StoreFailure) -> [EventId: ClearArrivalMark] in
                var marks: [EventId: ClearArrivalMark] = [:]
                for event in [before, after] {
                    marks[event] = try ArrivalEventReading.event(event, account: account, in: snapshot)?.clear
                }
                return marks
            }

            // Assert
            #expect(marks[before] == .notEncrypted, "\(marks)")
            #expect(marks[after] == .sentInClear(.message), "\(marks)")
            #expect(program[before] == .unmarked)
            #expect(program[after] == .notEncrypted)
        }
    }

    /// Sends `content` as Bob straight to tuwunel, unencrypted, and returns the event's ID.
    static func sendClear(_ content: JSONValue, in room: RoomId, fixture: HistoryFixture) async throws -> EventId {
        let answer = try await fixture.net.server.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/clear-\(UUID().uuidString)", body: content),
            as: fixture.bob.account
        ).requiring(status: 200..<300, path: "send").document().root
        return try answer.decode(EventId.self, at: "event_id")
    }

    /// The authenticity Alice's timeline shows on each of `events`, once every one of them has a row.
    @MainActor
    private static func observeMarks(fixture: HistoryFixture, room: RoomId, events: [EventId]) async throws -> [EventId: AuthenticityMark] {
        let frames = MarkFrames()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: fixture.net.account, ownUser: fixture.alice, ownDevice: try DeviceId("CLEARMARK"), reader: fixture.readers, feed: fixture.feed,
            scheduler: frames, pagination: PaginationSource(fixture.controller), events: fixture.loader, retryClock: fixture.time.continuous, echoes: MarkNoEchoes(),
            freshness: FreshnessBoard(),
            warm: WarmTimelines(), formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
        let timeline = TimelineModel(context: context, room: room, thread: .main)
        await frames.run { Set(marks(in: timeline).keys).isSuperset(of: events) }
        return marks(in: timeline)
    }

    /// The authenticity of every message row of `timeline`, by event.
    @MainActor
    private static func marks(in timeline: TimelineModel) -> [EventId: AuthenticityMark] {
        var found: [EventId: AuthenticityMark] = [:]
        for row in timeline.rows {
            if case .message(let message) = row.content {
                found[message.header.event] = message.header.authenticity
            }
        }
        return found
    }
}

/// No outgoing items.
private struct MarkNoEchoes: EchoSource {
    /// None.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        []
    }
}

/// A frame scheduler the test drives: a frame runs as soon as a client asked for one, so the test waits on the model's
/// own requests, never on a clock.
@MainActor
private final class MarkFrames: FrameScheduling {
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
