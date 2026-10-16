import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The send queue's durability against tuwunel through the fault proxy (DC 12.2, 12.4, backbone 4.5): exactly
/// once, in queue order, with identical transaction IDs on every attempt. The oracle is tuwunel's own history
/// (`/messages` paged to the start) and the proxy's request log.
@Suite(.scratchDirectory)
struct SendDurabilityTests {
    /// BB-A15: the proxy forwards the `PUT` and drops its response; after a restart the send goes out again with the
    /// same transaction ID and the same bytes, and the server holds exactly one event. The first owner runs without
    /// sync and every response it gets is dropped, so neither the remote echo nor a retry can record the send before
    /// the restart: only the second owner's `PUT` can learn the outcome.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func sendResumesWithSameTransactionId() async throws {
        try await EngineFixture.with(suite: "w71-resume") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Resume")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room)
            let lostResponses = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .dropAfterForward)
            let send = try SendRoomEventCommand.text("exactly once", in: room)

            // Act
            try await first.running(sync: .off) { _ in
                try await first.submit(send)
                try await eventually("the dropped PUT reached the server", timeout: .seconds(30)) {
                    try await fixture.sent("m.room.message", in: room).count == 1
                }
            }
            let beforeRestart = try await first.phase(send.transaction)
            await first.release()
            try await fixture.net.proxy.removeRule(lostResponses)
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
            }
            let events = try await fixture.sent("m.room.message", in: room)
            let puts = setup.sender.puts
            await second.release()

            // Assert
            #expect(beforeRestart == .sending)
            #expect(events.map(\.body) == ["exactly once"])
            #expect(events.map(\.transaction) == [send.transaction.rawValue])
            #expect(puts.count >= 2)
            #expect(Set(puts.map(\.transaction)) == [send.transaction])
            #expect(Set(puts.map(\.body)).count == 1)
        }
    }

    /// C32: three messages typed offline, the room left for another (the target room is in each command) and the
    /// process killed; after a restart online the three land exactly once, in the order they were typed.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func offlineThreeSendsSurviveNavigationAndKill() async throws {
        try await EngineFixture.with(suite: "w71-offline") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Offline")
            let other = try await fixture.createRoom(name: "Elsewhere")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room, other)
            let sends = try ["one", "two", "three"].map { try SendRoomEventCommand.text($0, in: room) }
            setup.conditions.set(.unsatisfied)

            // Act
            try await first.running(sync: .off) { _ in
                for send in sends {
                    try await first.submit(send)
                }
                try await first.submit(try SendRoomEventCommand.text("elsewhere", in: other))
                try await eventually("the three items are queued") {
                    var queued = 0
                    for send in sends where try await first.phase(send.transaction) == .queued {
                        queued += 1
                    }
                    return queued == sends.count
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            setup.conditions.set(.satisfied)
            try await second.running { _ in
                for send in sends {
                    try await second.waitForPhase(send.transaction, "\(send.transaction) is recorded") { isSent($0) || $0 == nil }
                }
            }
            let events = try await fixture.sent("m.room.message", in: room)
            await second.release()

            // Assert
            #expect(events.map(\.body) == ["one", "two", "three"])
            #expect(events.map(\.transaction) == sends.map(\.transaction.rawValue))
        }
    }

    /// C54: the first of five messages is refused by the server; it stays at the head with its reason and the four
    /// behind it wait, none skipping it; after the user's retry all five land once, in order.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func firstOfFiveFailsThenSucceedsOrderPreserved() async throws {
        try await EngineFixture.with(suite: "w71-order") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Order")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let refusal = ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refused once"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .replace(refusal, forward: .never), times: 1)
            let sends = try (1...5).map { try SendRoomEventCommand.text("message \($0)", in: room) }

            // Act
            let failedPhase = try await owner.running { _ in
                for send in sends {
                    try await owner.submit(send)
                }
                return try await eventuallyFinds("the head fails", timeout: .seconds(60)) { () async throws -> [OutgoingItem]? in
                    let items = try await owner.repository.items(in: room)
                    guard case .some(.failed) = items.first?.queue else {
                        return nil
                    }
                    return items
                }
            }
            let beforeRetry = try await fixture.sent("m.room.message", in: room)
            try await owner.running { _ in
                try await owner.submit(RetryOutgoingCommand(room: room, item: sends[0].transaction), lane: .serial(.room(room)))
                for send in sends {
                    try await owner.waitForPhase(send.transaction, "\(send.transaction) is recorded") { isSent($0) || $0 == nil }
                }
            }
            let events = try await fixture.sent("m.room.message", in: room)
            await owner.release()

            // Assert
            #expect(failedPhase.first?.queue == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
            #expect(failedPhase.dropFirst().allSatisfy { $0.phase == .queued })
            #expect(beforeRetry.isEmpty)
            #expect(events.map(\.body) == (1...5).map { "message \($0)" })
            #expect(events.map(\.transaction) == sends.map(\.transaction.rawValue))
        }
    }
}
