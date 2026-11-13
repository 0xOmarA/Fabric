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
                try await first.untilPuts(atLeast: 1, sending: send.transaction, "the first PUT comes back")
                return try await fixture.net.proxy.finishedLog { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") }
            }
            let reachedServer = try await fixture.sent("m.room.message", in: room)
            let beforeRestart = try await first.phase(send.transaction)
            await first.release()
            try await fixture.net.proxy.removeRule(lostResponses)
            let second = try await SendOwner.acquire(fixture, setup: setup)
            let resent = try await second.running { _ in
                let resent = try await second.untilPuts(atLeast: 2, sending: send.transaction, "the resent PUT comes back")
                try await second.waitForSent(send.transaction, "the send is recorded")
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
                    try await second.waitForSent(send.transaction, "\(send.transaction) is recorded")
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
                        case .sent, .failed, .blocked, .withdrawn: return transaction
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
                    try await owner.waitForSent(send.transaction, "\(send.transaction) is recorded")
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

    /// The send suites' arrival wait: a send the server refuses for good (`M_FORBIDDEN` on every `PUT`) while sync runs
    /// ends `waitForSent` at once with the failed phase. Sync's long poll keeps the work from going idle, so a wait that
    /// read only for `sent` or a gone row would stay open until the runner's watchdog; this one names the phase.
    @Test
    func refusedSendEndsTheSentWaitWhileSyncRuns() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Refused")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let refusal = ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refused for good"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .replace(refusal, forward: .never))
            let send = try SendRoomEventCommand.text("never lands", in: room)

            // Act
            let ended = try await owner.running(sync: .on) { _ in
                try await owner.submit(send)
                do {
                    return WaitEnd.returned(try await owner.waitForSent(send.transaction, "the refused send is recorded"))
                } catch let failure as SendPhaseWaitFailure {
                    return WaitEnd.failed(failure)
                }
            }
            let events = try await fixture.sent("m.room.message", in: room)
            await owner.release()

            // Assert
            #expect(ended == .failed(.needsUser("the refused send is recorded", item: send.transaction, phase: .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))))
            #expect(events.isEmpty)
        }
    }

    /// The send suites' arrival wait watches the engine's retry timer: a send whose `PUT` the server answers 503 (every
    /// time) while sync runs ends `waitForSent` at once, naming the first backoff the timer sleeps, which only the test
    /// would move the fixture's clocks past; the row stays `sending` and is neither failed nor blocked, so without this
    /// stop the wait would stay open until the runner's watchdog.
    @Test
    func unavailableServerEndsTheSentWaitAtTheRetryTimerWhileSyncRuns() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Unavailable")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let unavailable = ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN", "error": "unavailable"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .replace(unavailable, forward: .never))
            let send = try SendRoomEventCommand.text("backs off", in: room)
            let firstBackoff = RetryPolicy.backoff(profile: SendRoomEventKind.profile, attempt: .first, jitter: .none)

            // Act
            let ended = try await owner.running(sync: .on) { _ in
                try await owner.submit(send)
                do {
                    return WaitEnd.returned(try await owner.waitForSent(send.transaction, "the unavailable send is recorded"))
                } catch let failure as SendPhaseWaitFailure {
                    return WaitEnd.failed(failure)
                }
            }
            let phase = try await owner.phase(send.transaction)
            let puts = setup.sender.puts
            await owner.release()

            // Assert
            #expect(ended == .failed(.retrying("the unavailable send is recorded", after: firstBackoff)))
            #expect(phase == .sending)
            #expect(puts.map(\.transaction) == [send.transaction])
        }
    }

    /// The send suites' arrival wait reads the room's lane: a send queued behind one the server refused for good (one
    /// `M_FORBIDDEN`) never starts, so while sync runs `waitForSent` on it ends at once, naming the refused item and its
    /// phase, instead of waiting for a phase the queued send cannot reach.
    @Test
    func sendQueuedBehindARefusedOneEndsTheSentWaitWhileSyncRuns() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Behind")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let refusal = ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refused once"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .replace(refusal, forward: .never), times: 1)
            let refused = try SendRoomEventCommand.text("refused", in: room)
            let behind = try SendRoomEventCommand.text("queued behind", in: room)

            // Act
            let ended = try await owner.running(sync: .on) { _ in
                try await owner.submit(refused)
                try await owner.submit(behind)
                do {
                    return WaitEnd.returned(try await owner.waitForSent(behind.transaction, "the queued send is recorded"))
                } catch let failure as SendPhaseWaitFailure {
                    return WaitEnd.failed(failure)
                }
            }
            let behindPhase = try await owner.phase(behind.transaction)
            await owner.release()

            // Assert
            #expect(ended == .failed(.needsUser("the queued send is recorded", item: refused.transaction, phase: .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))))
            #expect(behindPhase == .queued)
        }
    }

    /// The send suites' `PUT` wait: once a `PUT` the server refused for good came back, a wait for a second one (which
    /// only a resend would bring) ends at once while sync runs, naming the refused send, instead of waiting on the
    /// recorder for a `PUT` that nothing sends.
    @Test
    func refusedSendEndsThePutWaitWhileSyncRuns() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "No resend")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let refusal = ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refused for good"]))
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .replace(refusal, forward: .never))
            let send = try SendRoomEventCommand.text("never resent", in: room)

            // Act
            let ended = try await owner.running(sync: .on) { _ in
                try await owner.submit(send)
                do {
                    return PutWaitOutcome.returned(try await owner.untilPuts(atLeast: 2, sending: send.transaction, "a second PUT comes back"))
                } catch let failure as SendPhaseWaitFailure {
                    return PutWaitOutcome.failed(failure)
                }
            }
            let puts = setup.sender.puts
            await owner.release()

            // Assert
            #expect(ended == .failed(.needsUser("a second PUT comes back", item: send.transaction, phase: .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))))
            #expect(puts.map(\.transaction) == [send.transaction])
        }
    }
}

/// How a `SendOwner.untilPuts(atLeast:sending:_:)` in the refused-send test ended.
private enum PutWaitOutcome: Sendable, Equatable {
    /// It returned this.
    case returned(CountWait)
    /// It threw this failure.
    case failed(SendPhaseWaitFailure)
}

/// How the refused send's `waitForSent` ended.
private enum WaitEnd: Sendable, Equatable {
    /// It returned this phase (`nil`: the row is gone).
    case returned(OutgoingPhase?)
    /// It threw this failure.
    case failed(SendPhaseWaitFailure)
}

/// The first of the order test's five rows to reach a terminal phase, and the room's items then.
private struct RefusedHead: Sendable {
    /// Its transaction, which the user's retry names.
    let transaction: TransactionId
    /// The room's outgoing items, in queue order.
    let items: [OutgoingItem]
}
