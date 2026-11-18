import FabricCore
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The runtime's half of the search file's running (`docs/research/search-move.md` section 2): with the switch on the
/// search file and an engine linked, the owner registers the engine's stage with the store's projections and runs the
/// engine's owner work with its own handle and every store commit, until the lease ends; with the shipped engine it
/// makes no owner at all. The engine is a recording stand-in, so what the runtime hands it is what is seen.
@Suite(.scratchDirectory, .serialized)
struct SearchFileOwnerRuntimeTests {
    /// The owned account's store runs the engine's stage, and the engine's work runs once with the owner's own search
    /// file handle, wakes after a store commit the owner makes, and ends when the process quits. Fails if the stage
    /// were not composed (outbox rows would never be written), if the work were not started or got another handle, if
    /// its commits were not the lease's (no drain would follow a commit), or if the work outlived the lease.
    @Test func theOwnerRunsTheEnginesWorkOnItsFileAndItsCommits() async throws {
        // Arrange
        let engine = RecordingOwnerEngine()
        let rig = try await RetryRig.start(role: .app, search: .searchFile, searchEngine: engine)
        await rig.rest()
        let runtime = try #require(await rig.runtime.coordinator.runtime(of: rig.account))
        let handle = try #require(runtime.searchFile)
        let wakeupsBefore = engine.owner.wakeups

        // Act
        try await runtime.writer.write(
            .job(JobName("test.searchFileCommit"), TraceID.random()),
            context: CommitContext(attention: .none, now: rig.time.timeSource.continuousNow, receivedAt: rig.time.timeSource.continuousNow)
        ) { txn throws(StoreFailure) in
            try txn.execute(SearchOwnerTestWrite.mark, NoBindings(), effect: .bookkeeping)
        }.value
        await rig.rest()
        let wakeupsAfter = engine.owner.wakeups
        let names = runtime.projectionNames
        let ranOn = engine.owner.handles
        await rig.quit()

        // Assert
        #expect(engine.accounts == [rig.account])
        #expect(names.contains(RecordingStage.name))
        #expect(ranOn.count == 1)
        #expect(ranOn.first === handle)
        #expect(wakeupsAfter > wakeupsBefore)
        #expect(engine.owner.ended == 1)
    }

    /// With the engine production ships (`shipped`), a linked search file engine is never asked for an owner: no stage,
    /// no work. Fails if the owner were made whatever the switch says.
    @Test func theShippedEngineMakesNoOwner() async throws {
        // Arrange
        let engine = RecordingOwnerEngine()
        let rig = try await RetryRig.start(role: .app, search: .shipped, searchEngine: engine)

        // Act
        await rig.rest()
        let names = await rig.runtime.coordinator.runtime(of: rig.account)?.projectionNames ?? []
        await rig.quit()

        // Assert
        #expect(engine.accounts.isEmpty)
        #expect(!names.contains(RecordingStage.name))
        #expect(engine.owner.handles.isEmpty)
    }
}

/// A search file engine whose owner's side records what the runtime hands it.
final class RecordingOwnerEngine: SearchFileEngineMaking {
    /// The one owner it gives.
    let owner = RecordingFileOwner()
    /// The accounts it made an owner for.
    private let made = Mutex<[AccountKey]>([])

    /// The accounts it made an owner for, in order.
    var accounts: [AccountKey] { made.withLock { $0 } }

    /// A search that never covers a scope, so today's engine answers.
    func account(_ parts: AccountSearchParts) -> any SearchFileSearch {
        UncoveringSearch()
    }

    /// The recording owner.
    func owner(account: AccountKey, user: UserId) -> (any SearchFileOwner)? {
        made.withLock { $0.append(account) }
        return owner
    }
}

/// An owner's side that records its runs: the handle of each, the commits it woke for, and how many ended.
final class RecordingFileOwner: SearchFileOwner {
    /// What it saw.
    private let seen = Mutex<(handles: [SearchFileHandle], wakeups: Int, ended: Int)>(([], 0, 0))
    /// The stage.
    let stage: any Projection = RecordingStage()

    /// The handles of its runs.
    var handles: [SearchFileHandle] { seen.withLock { $0.handles } }
    /// The commits its runs woke for.
    var wakeups: Int { seen.withLock { $0.wakeups } }
    /// The runs that ended.
    var ended: Int { seen.withLock { $0.ended } }

    /// Records the handle, then each commit, until cancelled.
    func run(_ work: SearchFileOwnerWork) async {
        seen.withLock { $0.handles.append(work.handle) }
        for await _ in work.commits.wakeups {
            _ = work.commits.drain()
            seen.withLock { $0.wakeups += 1 }
        }
        seen.withLock { $0.ended += 1 }
    }

    /// Nothing.
    func signOut() async {}
}

/// A stage that derives nothing, so the test sees whether the composition registered it.
struct RecordingStage: Projection {
    /// `RecordingSearchStage`.
    static let name = ProjectionName("RecordingSearchStage")
    /// Where the writer's stage runs.
    static let stage = ProjectionStage.deferredMarks
    /// The timeline.
    static let inputs: Set<InputKind> = [.timeline]
    /// As the writer's stage.
    static let output = InputKind.searchCoverage

    /// Nothing.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// Nothing.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}

/// A search file engine's search that covers nothing.
struct UncoveringSearch: SearchFileSearch {
    /// Never.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool { false }
    /// Not reached: nothing is covered.
    func pager() -> any MessageSearchPaging { NoPages() }
    /// No words.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] { [] }
}

/// Pages that are never asked for.
struct NoPages: MessageSearchPaging {
    /// Superseded.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome { .superseded }
    /// No counts.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? { nil }
}

/// One bookkeeping write that changes no searchable input.
enum SearchOwnerTestWrite: StoreStatement {
    /// The write.
    case mark

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL: a `search_state` row nothing reads.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES ('test.searchFileCommit', 1)" }
    /// The search module.
    var module: SchemaModuleID { .search }
}
