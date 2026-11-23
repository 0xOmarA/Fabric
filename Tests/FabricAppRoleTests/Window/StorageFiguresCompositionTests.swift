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
