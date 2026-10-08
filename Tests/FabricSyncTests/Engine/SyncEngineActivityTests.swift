import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN 1.2.4's App Nap rule for the sync engine: each applied response runs under one activity assertion, begun before
/// its first unit commits and ended after its last, and no assertion is held while the engine waits for the server.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SyncEngineActivityTests {
    /// Two responses with rooms and messages are applied: every committed unit lies inside an assertion, every
    /// request wait lies outside one, and each begin has its end.
    @Test func everyAppliedResponseIsHeldAndNoRequestWaitIs() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let room = "!nap:example.org"
        let me = LocalEngine.me.rawValue
        let first = SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)],
            timeline: [SyntheticSync.message("$first", sender: me, body: "first")])
        let second = SyntheticSync.room(room, state: [], timeline: [SyntheticSync.message("$second", sender: me, body: "second")])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [first])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [second])))
        let log = ActivityLog()
        let parts = SyncEngineParts(
            store: local.fixture.store, writer: local.writer, readers: local.readers, sender: local.server, bytes: NoResponseBytes(),
            crypto: local.crypto, verification: local.verification, kinds: local.kinds, user: LocalEngine.me, role: .agent, time: .system, observer: LoggedSyncObserver(log: log),
            jitter: .none, activity: LoggedActivity(log: log))
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts, stop: stop)

        // Act
        let running = Task { try await engine.run() }
        while try await local.read({ snapshot throws(StoreFailure) in try Self.token(in: snapshot) }) != "s2" {
            try await Task.sleep(for: .milliseconds(5))
        }
        stop.request(.terminating)
        _ = try await running.value
        let split = log.split

        // Assert
        let begins = log.entries.filter { $0 == .began(.syncBatch) }.count
        let ends = log.entries.filter { $0 == .ended(.syncBatch) }.count
        #expect(begins >= 2)
        #expect(begins == ends)
        #expect(split.open == 0)
        #expect(split.held.filter { $0 == .segment }.count >= 2)
        #expect(!split.free.contains(.segment))
        #expect(!split.held.contains(.polling))
        #expect(split.free.filter { $0 == .polling }.count >= 2)
    }

    /// The stored streaming token, or none.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}
