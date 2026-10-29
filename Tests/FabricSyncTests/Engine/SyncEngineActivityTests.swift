import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN 1.2.4's App Nap rule for the sync engine: each applied response runs under one activity assertion, begun before
/// its first unit commits and ended after its last, and no assertion is held while the engine waits for the server.
@Suite(.scratchDirectory)
struct SyncEngineActivityTests {
    /// Two responses of one room each are applied, one unit each, and the request after them parks: the log is exactly
    /// a free poll, a held unit, a free poll, a held unit and the free poll that parked, each hold begun and ended.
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
            crypto: local.crypto, verification: local.verification, kinds: local.kinds, user: LocalEngine.me, role: .agent, time: local.time.timeSource,
            observer: LoggedSyncObserver(log: log), jitter: .none, activity: LoggedActivity(log: log))

        // Act
        let reason = try await local.start(parts).stop(whenParkedFrom: "s2")

        // Assert
        let held: [ActivityEntry] = [.began(.syncBatch), .segment, .ended(.syncBatch)]
        #expect(log.entries == [.polling] + held + [.polling] + held + [.polling])
        #expect(log.split.open == 0)
        #expect(reason == .terminating)
    }
}
