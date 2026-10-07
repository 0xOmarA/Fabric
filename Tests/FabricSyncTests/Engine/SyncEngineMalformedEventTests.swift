import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import OSLog
import Testing

/// PN-S15 at the sync engine (backbone 7.1, 8.2; DC 6.4 "Item isolation"): malformed timeline events never fail their
/// batch or room, and the unit that held them writes one `error` line counting them, so the owner's log shows a server
/// sending broken events. The system variant (`PushRuleSystemTests.malformedEventDoesNotDropOthersInItsBatch`) runs
/// the same through tuwunel and the fault proxy and reads the host's log with `log show`.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SyncEngineMalformedEventTests {
    /// A batch holds three good messages, two events whose content is not an object (identity readable: kept inert)
    /// and one with no `event_id` (no slot: dropped): the good and the inert events are stored, and this process's log
    /// holds one `error` line on the sync category counting two kept, one dropped, by reason.
    @Test func malformedTimelineEventsAreCountedInOneErrorLineAndOthersApply() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let room = "!malformed:example.org"
        let me = LocalEngine.me.rawValue
        let good = ["$good-1", "$good-2", "$good-3"]
        let inert = ["$inert-1", "$inert-2"]
        let timeline =
            [SyntheticSync.message(good[0], sender: me, body: "one")]
            + inert.map { #"{"event_id":"\#($0)","type":"m.room.message","sender":"\#(me)","origin_server_ts":2000,"content":"not an object"}"# }
            + [#"{"type":"m.room.message","sender":"\#(me)","origin_server_ts":2000,"content":{"msgtype":"m.text","body":"no id"}}"#]
            + [SyntheticSync.message(good[1], sender: me, body: "two"), SyntheticSync.message(good[2], sender: me, body: "three")]
        let section = SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)],
            timeline: timeline)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [section])))
        let start = Date().addingTimeInterval(-1)
        let ids = try (good + inert).map { try EventId($0) }

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let stored = try await local.read { snapshot throws(StoreFailure) in
            try ids.filter { id throws(StoreFailure) in
                guard case .interned = try snapshot.lookup(id) else {
                    return false
                }
                return true
            }
        }
        let lines = try Self.syncErrors(since: start).filter { $0.hasPrefix("malformed timeline events:") }

        // Assert
        #expect(stored == ids)
        #expect(lines == ["malformed timeline events: 2 kept inert, 1 dropped (missingKey=1 typeMismatch=2)"])
    }

    /// The stored streaming token, or none.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }

    /// This process's `error` entries on Fabric's sync category since `start`, read in-process from its own log store
    /// (no attach, no prompt).
    private static func syncErrors(since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@", BuildIdentity.bundleIdentifier, LogCategory.sync.rawValue)
        return try store.getEntries(at: store.position(date: start), matching: predicate).compactMap { entry in
            guard let log = entry as? OSLogEntryLog, log.level == .error else {
                return nil
            }
            return log.composedMessage
        }
    }
}
