import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The send queue's durability against tuwunel through the fault proxy (DC 12.2, 12.4, backbone 4.5): exactly
/// once, in queue order, with identical transaction IDs on every attempt. The oracle is tuwunel's own history
/// (`/messages` paged to the start) and the proxy's request log. Every wait is an event: a `PUT` coming back to the
/// recorder (`SendRecorder.untilPuts(atLeast:)`), the proxy finishing a logged request, or a commit of the owner's
/// writer showing a terminal phase; the engines run on the fixture's clocks, which the tests never move.
@Suite(.scratchDirectory)
struct SendDurabilityTests {
    /// BB-A15: the proxy forwards the `PUT` and drops its response; after a restart the send goes out again with the
    /// same transaction ID and the same bytes, and the server holds exactly one event. The first owner runs without
    /// sync and every response it gets is dropped, so neither the remote echo nor a retry can record the send before
    /// the restart (its retry timer sleeps on the fixture's clocks, which the test never moves): only the second
    /// owner's `PUT` can learn the outcome. Exactly two `PUT`s leave, both of the one transaction.
    @Test
    func sendResumesWithSameTransactionId() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Resume")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room)
            let lostResponses = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .dropAfterForward)
            let send = try SendRoomEventCommand.text("exactly once", in: room)

            // Act
            let dropped = try await first.running(sync: .off) { _ in
                try await first.submit(send)
                _ = await setup.sender.untilPuts(atLeast: 1)
                return try await fixture.net.proxy.finishedLog { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") }
            }
            let reachedServer = try await fixture.sent("m.room.message", in: room)
            let beforeRestart = try await first.phase(send.transaction)
            await first.release()
            try await fixture.net.proxy.removeRule(lostResponses)
            let second = try await SendOwner.acquire(fixture, setup: setup)
            let resent = try await second.running { _ in
                let resent = await setup.sender.untilPuts(atLeast: 2)
                try await second.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
                return resent
            }
            let events = try await fixture.sent("m.room.message", in: room)
            let puts = setup.sender.puts
            await second.release()

            // Assert
            #expect(dropped.count == 1)
            #expect(reachedServer.map(\.body) == ["exactly once"])
            #expect(beforeRestart == .sending)
            #expect(resent == .reached)
            #expect(events.map(\.body) == ["exactly once"])
            #expect(events.map(\.transaction) == [send.transaction.rawValue])
            #expect(puts.count == 2)
            #expect(puts.map(\.transaction) == [send.transaction, send.transaction])
            #expect(Set(puts.map(\.body)).count == 1)
        }
    }

    /// C32: three messages typed offline, the room left for another (the target room is in each command) and the
    /// process killed; after a restart online the three land exactly once, in the order they were typed.
    @Test
    func offlineThreeSendsSurviveNavigationAndKill() async throws {
        try await EngineFixture.with { fixture in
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
                let transactions = sends.map(\.transaction)
                _ = try await first.untilCommitted("the three items are queued") { snapshot throws(StoreFailure) -> Bool? in
                    for transaction in transactions {
                        guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot), record.phase == .queued else {
                            return nil
                        }
                    }
                    return true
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
    /// behind it wait, none skipping it; after the user's retry all five land once, in order. The engine runs without
    /// sync, so each wait reads a terminal phase (the first of the five rows to reach one, then each item sent) and
    /// fails at once when the work goes idle first; the order is the `#expect`s'.
    @Test
    func firstOfFiveFailsThenSucceedsOrderPreserved() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Order")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let refusal = ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refused once"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .replace(refusal, forward: .never), times: 1)
            let sends = try (1...5).map { try SendRoomEventCommand.text("message \($0)", in: room) }

            // Act
            let transactions = sends.map(\.transaction)
            let refused = try await owner.running(sync: .off) { _ in
                for send in sends {
                    try await owner.submit(send)
                }
                let first = try await owner.untilCommitted("one of the five reaches a terminal phase") { snapshot throws(StoreFailure) -> TransactionId? in
                    for transaction in transactions {
                        guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot) else {
                            return transaction
                        }
                        switch record.phase {
                        case .sent, .failed, .blocked: return transaction
                        case .queued, .waiting, .uploading, .sending: continue
                        }
                    }
                    return nil
                }
                return RefusedHead(transaction: first, items: try await owner.repository.items(in: room))
            }
            let failedPhase = refused.items
            let beforeRetry = try await fixture.sent("m.room.message", in: room)
            try await owner.running(sync: .off) { _ in
                try await owner.submit(RetryOutgoingCommand(room: room, item: refused.transaction), lane: .serial(.room(room)))
                for send in sends {
                    try await owner.waitForPhase(send.transaction, "\(send.transaction) is recorded") { isSent($0) || $0 == nil }
                }
            }
            let events = try await fixture.sent("m.room.message", in: room)
            await owner.release()

            // Assert
            #expect(refused.transaction == sends[0].transaction)
            #expect(failedPhase.first?.queue == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
            #expect(failedPhase.dropFirst().allSatisfy { $0.phase == .queued })
            #expect(beforeRetry.isEmpty)
            #expect(events.map(\.body) == (1...5).map { "message \($0)" })
            #expect(events.map(\.transaction) == sends.map(\.transaction.rawValue))
        }
    }
}

/// The first of the order test's five rows to reach a terminal phase, and the room's items then.
private struct RefusedHead: Sendable {
    /// Its transaction, which the user's retry names.
    let transaction: TransactionId
    /// The room's outgoing items, in queue order.
    let items: [OutgoingItem]
}
