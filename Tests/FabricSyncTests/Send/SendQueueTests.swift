import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The room's send queue over a scripted homeserver (DC 12.2 to 12.4): one ordered queue per room, a failed head
/// that blocks the room until the user acts, and the size check before any request. The engine runs on the harness's
/// manual clocks until it has nothing left to do, so a message that was not sent provably never will be.
@Suite(.scratchDirectory)
struct SendQueueTests {
    /// Three queued messages go out once each, in queue order, each under its own transaction ID; each intent succeeds
    /// and each row shows the event the server returned.
    @Test func threeQueuedSendsArePutOnceEachInQueueOrder() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let sends = try ["one", "two", "three"].map { try SendHarness.text($0) }
        var intents: [IntentID] = []
        for send in sends {
            intents.append(try await harness.submit(send))
        }

        // Act
        let outcomes = try await harness.settle(intents)
        var phases: [OutgoingPhase] = []
        for send in sends {
            if case .found(let record) = try await harness.outgoing(send.transaction) {
                phases.append(record.phase)
            }
        }
        let left = try await harness.intents()

        // Assert
        #expect(outcomes == [.succeeded, .succeeded, .succeeded])
        #expect(harness.server.puts.map(\.transaction) == sends.map(\.transaction))
        #expect(phases == (try sends.map { .sent(try EventId("$\($0.transaction.rawValue)")) }))
        #expect(left.isEmpty)
    }

    /// A content above the 65,536 bytes of an event is blocked in `prepare`: the row shows the size, the intent fails,
    /// and nothing reaches the server.
    @Test func contentOverTheEventSizeLimitIsBlockedWithoutARequest() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text(String(repeating: "x", count: 70_000))
        let intent = try await harness.submit(send)

        // Act
        let outcome = try await harness.settle(intent)
        let record = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        // Assert
        guard case .found(let row) = record, case .blocked(.contentTooLarge(let bytes)) = row.phase else {
            Issue.record("the send was not blocked for its size: \(record)")
            return
        }
        #expect(bytes > 65_536)
        #expect(outcome == .failed(.rejected(try ErrorCode("M_TOO_LARGE"))))
        #expect(intents == ["sync.sendRoomEvent:5"])
        #expect(harness.server.puts.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// A refused head fails at the head of the room's queue and the message behind it is never sent while it stands
    /// (C54): with the engine idle, only the head's `PUT` exists. After the user's retry both go out, in order, the
    /// head's second `PUT` identical to its first.
    @Test func refusedHeadHoldsTheMessageBehindUntilTheUserRetries() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .forbidden, status: 403)
        let head = try SendHarness.text("head")
        let behind = try SendHarness.text("behind")
        let headIntent = try await harness.submit(head)
        let behindIntent = try await harness.submit(behind)
        let blocked = try await harness.settle([headIntent, behindIntent])
        let putsWhileBlocked = harness.server.puts.map(\.transaction)
        let firstItem = try await harness.repository.items(in: SendHarness.room).first?.queue

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: head.transaction))
        let retried = try await harness.settle(behindIntent)
        var phases: [OutgoingPhase] = []
        for send in [head, behind] {
            if case .found(let record) = try await harness.outgoing(send.transaction) {
                phases.append(record.phase)
            }
        }

        // Assert
        let forbidden = try ErrorCode("M_FORBIDDEN")
        #expect(blocked == [.failed(.rejected(forbidden)), nil])
        #expect(putsWhileBlocked == [head.transaction])
        #expect(firstItem == .failed(.rejected(forbidden)))
        #expect(retried == .succeeded)
        #expect(harness.server.puts.map(\.transaction) == [head.transaction, head.transaction, behind.transaction])
        #expect(Set(harness.server.puts.prefix(2).map(\.body)).count == 1)
        #expect(phases == [.sent(try EventId("$\(head.transaction.rawValue)")), .sent(try EventId("$\(behind.transaction.rawValue)"))])
    }
}
