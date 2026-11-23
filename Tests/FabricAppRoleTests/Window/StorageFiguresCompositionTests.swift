import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Settings › Storage over the production composition (third audit ST1): a store whose report cannot be read is said
/// with Try Again, never "Measuring…" for good, and Try Again reads it again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StorageFiguresCompositionTests {
    /// The store's compaction record is unreadable (a negative over-budget figure, a corrupt row): Storage says the account's storage
    /// could not be measured instead of measuring for good. Once the row is whole again, Try Again shows the figures.
    @Test func anUnreadableReportIsSaidAndTryAgainReadsItAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try txn.execute(CompactionBudgetWrite.negative, NoBindings(), effect: .bookkeeping)
            }
        }
        await open.waitUntilOwned()
        let key = open.account.key
        open.window.openSettings(.storage)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .storage)
        await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.store != .measuring }
        _ = await open.scene.rest()
        let failed = panes.storageFigures().first { $0.account.key == key }?.store

        // Act
        let owner = open.session.surface.owner
        try await open.scene.settled(throwing: {
            try await owner.write { txn throws(StoreFailure) in try txn.execute(CompactionBudgetWrite.restored, NoBindings(), effect: .bookkeeping) }
        })
        let readable = try await open.scene.read(key) { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot).settings.budget.value }
        let readers = open.session.surface.readers
        await open.scene.settle(untilAsync: {
            (try? await readers.read { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot) }.value) != nil
        })
        let logs = await Self.retryErrors {
            panes.remeasure(key)
            await open.scene.settle { panes.storageFigures().first { $0.account.key == key }?.retention != nil }
        }
        let afterRetry = panes.storageFigures().first { $0.account.key == key }
        let measured = afterRetry?.retention?.usedBytes
        await open.close()

        // Assert
        #expect(failed == .unmeasured)
        #expect(readable == StoreBytes.defaultBudget.value)
        #expect(measured != nil, "storage state \(String(describing: afterRetry?.store)), retry errors \(logs)")
    }

    /// The public storage read errors emitted while Try Again runs, when the test build can tap the log.
    private static func retryErrors(while remeasure: () async -> Void) async -> [String] {
        #if DEBUG
            await LogTap.listen { tap in
                await remeasure()
                return tap.records.map(\.publicText).filter { $0.contains("the storage report could not be read") }
            }
        #else
            await remeasure()
            return []
        #endif
    }
}

/// The compaction record's budget, broken and made whole again.
private enum CompactionBudgetWrite: StoreStatement {
    /// A negative over-budget figure: the record reads as a corrupt row.
    case negative
    /// No row, which reads as the initial record with the default budget.
    case restored

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .negative:
            """
            INSERT INTO compaction_state (id, last_run_commit, over_budget_bytes, over_budget_commit, checkpoint, budget_bytes, encrypted_history)
            VALUES (1, 0, -1, 1, 1, 4000000000, 1) ON CONFLICT (id) DO UPDATE SET over_budget_bytes = -1, over_budget_commit = 1
            """
        case .restored: "DELETE FROM compaction_state WHERE id = 1"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
