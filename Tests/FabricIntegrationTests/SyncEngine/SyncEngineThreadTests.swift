import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Threads through the stream (DC 8.5; C89). Bob, a nio peer, writes the threads; the oracle is the order in which
/// tuwunel accepted his events.
@Suite(.scratchDirectory)
struct SyncEngineThreadTests {
    /// C89: Alice joins after Bob posted a thread root behind 25 messages; Bob's next reply reaches her through the
    /// stream, is assigned to the thread of the root she never stored, and the thread's summary exists without it (the
    /// root renders as a placeholder fetched by ID).
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func lateJoinerSeesReplyUnderPlaceholderRoot() async throws {
        try await EngineFixture.with(suite: "w61-late-thread") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let room = try await bob.createRoom(name: "Threads", encryption: .plain, invite: [fixture.alice])
            let root = try await bob.sendText("thread root", to: room)
            for index in 0..<25 {
                try await bob.sendText("filler \(index)", to: room)
            }
            try await fixture.join(room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            let reply = try await bob.sendThreadReply("late reply", root: root, to: room)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(reply, in: room, snapshot) }
            let assigned = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadRoot(of: reply, snapshot) }
            let replies = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadReplies(of: root, snapshot) }
            let rootPlaced = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(root, in: room, snapshot) }
            await bob.stop()

            // Assert
            #expect(assigned == root.rawValue)
            #expect(replies == 1)
            #expect(!rootPlaced)
            await owner.release()
        }
    }

    /// C89: forty thread replies interleaved with main messages arrive over four sessions of the engine; the thread's
    /// order holds each reply exactly once, in the order tuwunel accepted them.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func fortyInterleavedRepliesOnceInOrder() async throws {
        try await EngineFixture.with(suite: "w61-forty") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            let root = try await bob.sendText("root", to: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(root, in: room, snapshot) }
            var replies: [EventId] = []

            // Act
            for round in 0..<4 {
                for index in 0..<10 {
                    replies.append(try await bob.sendThreadReply("reply \(round)-\(index)", root: root, to: room))
                    if index < 9 {
                        try await bob.sendText("main \(round)-\(index)", to: room)
                    }
                }
                let last = try #require(replies.last)
                try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
            }
            let order = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadOrder(of: root, snapshot) }
            let count = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadReplies(of: root, snapshot) }
            await bob.stop()

            // Assert
            #expect(order == replies.map(\.rawValue))
            #expect(count == 40)
            await owner.release()
        }
    }
}
