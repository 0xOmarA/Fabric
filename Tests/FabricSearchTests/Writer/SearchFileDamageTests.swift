@testable import FabricSearch
import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A damaged page of the search file (the sealed-pages author's note of 2026-11-17): the layer answers
/// `SQLITE_IOERR_DATA`, which reaches the store as `StoreFailure.io(code: 8202)`, and closes the file to writes. The
/// writer reads exactly that as "damaged: rebuild it", never as "try again", and never loops on it.
@Suite(.scratchDirectory)
struct SearchFileDamageTests {
    static let room = TestIDs.room("damage")

    /// Only `io(code: 8202)` is page damage; a write error, a full disk and a busy file are not. Fails if the writer
    /// takes every I/O error for damage (the deliberate mistake: comparing the primary code 10 only), which would
    /// rebuild the file on a passing write error, or misses 8202.
    @Test func onlyAPageThatFailsToOpenIsDamage() {
        let failures: [StoreFailure] = [.io(code: 8202), .io(code: 778), .io(code: 10), .diskFull, .busy, .corrupt]

        let damage = failures.map(SearchFileFailure.isPageDamage)

        #expect(damage == [true, false, false, false, false, false])
    }

    /// Once the file is damaged, a drain writes nothing, keeps the outbox row and says the file must be rebuilt, every
    /// time it is asked, without retrying; the open of the same process reports the rebuild; the file a rebuild makes
    /// takes the rows. Fails if damage is retried (a drain that writes or throws) or forgotten before the new file.
    @Test func damageStopsTheDrainUntilANewFile() async throws {
        let harness = try await SearchFileHarness.make()
        let message = TestEvent.text("after-damage", "waits for the rebuild", at: 1_700_000_000_000)
        await harness.live.recordDamage()
        try await harness.store.store([message], in: Self.room)

        let first = try await harness.live.step()
        let second = try await harness.live.step()
        let recovery = try await harness.live.recover()
        let outbox = try await harness.outbox()
        let recordsWhileDamaged = try await harness.records()
        let rebuilt = try await SharedDatabase.open(
            harness.fileURL.deletingLastPathComponent().appending(path: "rebuilt.sqlite"), kind: .uiState,
            modules: try SchemaModuleSet([StandInSearchFileModule.self]), profile: ConnectionProfile(.app),
            checkpoints: SearchFileHarness.everyCommit, checkpointObserver: harness.progress
        ).database
        let redo = try await harness.live.reopen(rebuilt)
        let damagedAfter = await harness.live.isDamaged

        #expect(first.verdict == .rebuild(.fileDamaged))
        #expect(second.verdict == .rebuild(.fileDamaged))
        #expect(first.counts == SearchWriteCounts())
        #expect(recovery.verdict == .rebuild(.fileDamaged))
        #expect(outbox == [message.id.rawValue])
        #expect(recordsWhileDamaged.isEmpty)
        #expect(!damagedAfter)
        #expect(redo.written == 1)
        let texts = try await rebuilt.read { txn throws(StoreFailure) in try txn.query(TestSearchSQL.records, NoBindings()) }.map(\.text)
        #expect(texts == ["waits for the rebuild"])
        await harness.close()
        await rebuilt.close()
    }
}
