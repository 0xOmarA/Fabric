import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Power loss across the opening of the search file (`SearchFileOpening`; DC 2.8.9, 20.3): a first open, the throwing
/// away of a file behind the store, and a key change's promotion are each cut at every durable instant of the store
/// and the search file (`PowerCutMatrix`). The next launch then opens the file twice: the first open repairs what the
/// cut left (at most one throw-away), the second finds the file as it is; and `moved` never names any file but the
/// current one.
@Suite(.scratchDirectory, .serialized)
struct SearchFileOpeningPowerLossTests {
    /// Every cut of a first open leaves a state the next launch repairs in one open and then keeps.
    @Test func everyCutOfAFirstOpenIsRepairedByTheNextLaunch() async throws {
        // Arrange
        let scenario = OpeningCutScenario(kind: .firstOpen)

        // Act
        let report = try await PowerCutMatrix.run(scenario: scenario, models: OpeningCutScenario.models) { cutCase, reading in
            OpeningCutScenario.violations(of: cutCase, in: reading, kind: .firstOpen)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.cuts >= 4)
    }

    /// Every cut of throwing away a file behind the store (a new generation recorded, the old files deleted, the new
    /// one created) leaves a state the next launch repairs in one open: never a loop of throw-aways, never a file a
    /// recorded key opens deleted, never `moved` naming a file that is gone.
    @Test func everyCutOfThrowingAFileAwayIsRepairedByTheNextLaunch() async throws {
        // Arrange
        let scenario = OpeningCutScenario(kind: .throwAway)

        // Act
        let report = try await PowerCutMatrix.run(scenario: scenario, models: OpeningCutScenario.models) { cutCase, reading in
            OpeningCutScenario.violations(of: cutCase, in: reading, kind: .throwAway)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.cuts >= 4)
    }

    /// Every cut of a key change's promotion (the next file renamed into place, then recorded) leaves the moved mark
    /// on the file that is there, and the next launch opens it without throwing it away.
    @Test func everyCutOfAKeyChangesPromotionKeepsTheMovedFile() async throws {
        // Arrange
        let scenario = OpeningCutScenario(kind: .promote)

        // Act
        let report = try await PowerCutMatrix.run(scenario: scenario, models: OpeningCutScenario.models) { cutCase, reading in
            OpeningCutScenario.violations(of: cutCase, in: reading, kind: .promote)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.cuts >= 2)
    }
}

/// Which opening a scenario cuts.
private enum OpeningCutKind: Sendable, Hashable {
    /// The first open of an account: a generation recorded, the file created.
    case firstOpen
    /// An open that finds the file behind the store: a new generation, the old files deleted, a new file.
    case throwAway
    /// An open that finds a key change's next file complete: renamed into place, then promoted.
    case promote
}

/// The one step of every scenario.
private enum OpeningCutStep: Sendable, Hashable, CustomStringConvertible {
    /// The account's search file is opened.
    case open

    /// The step as a finding names it.
    var description: String { "open" }
}

/// What the next launch finds: its two opens' outcomes, the files' generations, and where `moved` points.
private enum OpeningCutReading: Sendable, Hashable {
    /// Both opens returned.
    case opened(first: SearchFileOpening.Outcome, second: SearchFileOpening.Outcome, generation: UInt32, movedNamesTheFile: Bool?)
    /// An open or the reading failed (described).
    case refused(String)
}

/// One opening of a seeded account store, cut at every durable instant.
private struct OpeningCutScenario: PowerCutScenario {
    /// The opening cut.
    let kind: OpeningCutKind

    /// The account key every root uses.
    static let account = "0123456789abcdef0123456789abcdef"

    /// One step.
    var steps: [OpeningCutStep] { [.open] }

    /// Every unsynced write lost, and a seeded subset of them lost: the search file's commits are not synced
    /// (`synchronous = NORMAL`), so a subset tells a file whose creation landed only in part.
    static func models(_ point: PowerCutPoint) -> [PowerLossModel] {
        [.allUnsyncedWritesLost, .seededSubsetLost(seed: 17)]
    }

    /// The opening's connection: a scratch main database beside the store with the file attached for writing.
    static func connect(_ paths: AccountPaths) -> @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection {
        let main = paths.directory.appending(path: "opening-main.sqlite")
        return { attachment throws(StoreFailure) in try SearchFileScratch.writer(main, search: attachment) }
    }

    /// Opens the search file of the store in `root`.
    static func open(_ store: SearchStore) async throws -> SearchFileOpening.Opened {
        try await SearchFileOpening.open(paths: store.location.paths, state: SearchStoreState(store), connect: connect(store.location.paths))
    }

    /// The store in `root`, created; for a throw-away its file opened and the store's mark set past the file's; for a
    /// promotion its file opened and moved, a key change begun and its next file built.
    func seed(_ root: URL) async throws {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey(Self.account))
        _ = try await StoreTemplates.createAccountStore(location, modules: try SearchStore.modules(), creator: .app)
        let store = try await SearchStore.open(root: root, checkpoints: .manual)
        switch kind {
        case .firstOpen:
            break
        case .throwAway:
            let opened = try await Self.open(store)
            try await store.write { txn throws(StoreFailure) in
                try txn.execute(CutsBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, opened.identity.salt.bytes), effect: .bookkeeping)
                try txn.execute(CutsIntegerWrite.value, Parameters(SearchStateKey.buildCursor.rawValue, Int64(99)), effect: .bookkeeping)
                try txn.execute(CutsIntegerWrite.value, Parameters(SearchStateKey.appliedCommit.rawValue, Int64(100)), effect: .bookkeeping)
            }
        case .promote:
            let opened = try await Self.open(store)
            let next = try await store.write { txn throws(StoreFailure) in
                try txn.execute(CutsBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, opened.identity.salt.bytes), effect: .bookkeeping)
                let next = try SearchFileGenerations.beginKeyChange(in: &txn)
                return (next, try SearchFileGenerations.pageKey(of: next, in: txn))
            }
            let source = try Self.connect(location.paths)(opened.attachment)
            try SearchFileKeyChange.build(from: source, next: location.paths.nextSearchFile, key: next.1)
            source.close()
        }
        await store.close()
    }

    /// Opens the store and its search file once.
    func operate(_ root: URL, steps: PowerCutSteps<OpeningCutStep>) async throws {
        let store = try await SearchStore.open(root: root, checkpoints: .manual)
        try await steps.perform { _ in
            _ = try await Self.open(store)
        }
        await store.close()
    }

    /// The next launch: two opens, then where `moved` points.
    func read(_ image: URL) async -> OpeningCutReading {
        do {
            let store = try await SearchStore.open(root: image, checkpoints: .manual)
            let first = try await Self.open(store)
            let second = try await Self.open(store)
            let moved = try await store.read { snapshot throws(StoreFailure) in
                try snapshot.query(CutsMovedQuery.value, SearchStateKey.moved.rawValue).first
            }
            await store.close()
            return .opened(
                first: first.outcome, second: second.outcome, generation: second.identity.generation,
                movedNamesTheFile: moved.map { $0 == second.identity.salt.bytes })
        } catch {
            return .refused(String(describing: error))
        }
    }

    /// The oracle: the next launch opens; its second open keeps the file its first left (no loop of throw-aways); at
    /// most one throw-away beyond the operation's own; `moved` names the current file or nothing, and after a
    /// promotion it still names it.
    static func violations(of cutCase: PowerCutCase<OpeningCutStep>, in reading: OpeningCutReading, kind: OpeningCutKind) -> [String] {
        guard case .opened(_, let second, let generation, let moved) = reading else {
            return ["the next launch could not open the search file: \(reading)"]
        }
        var violations: [String] = []
        if second != .opened {
            violations.append("the second open did not keep the file: \(second)")
        }
        let highest: UInt32 =
            switch kind {
            case .firstOpen: 2
            case .throwAway: 3
            case .promote: 3
            }
        if generation > highest {
            violations.append("generation \(generation): more than one throw-away after the cut")
        }
        if moved == false {
            violations.append("moved names a file that is not the current one")
        }
        if kind == .promote, moved == nil, generation == 2 {
            violations.append("the promotion lost the moved mark")
        }
        return violations
    }
}

/// One blob value of `search_state`.
private enum CutsBlobWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One integer value of `search_state`.
private enum CutsIntegerWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// `moved`'s bytes.
private enum CutsMovedQuery: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'blob'" }
    /// `search`.
    var module: SchemaModuleID { .search }
}
