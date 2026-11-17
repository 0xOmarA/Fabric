import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// Power loss at every durable instant of each store file kind (backbone 2.4, F3; DC 20.3; docs/TESTING.md rule 5): a
/// `PowerCutMatrix` runs each kind's workload (its first open, commits, a `PASSIVE` checkpoint pass and the log
/// restart after it, and for the account store the compaction job's `TRUNCATE`), cuts the power just before and just
/// after every sync, truncate and delete, between its steps and after its last call, under every power-loss model
/// (every unsynced write lost, a seeded subset of them lost, a torn sector), and opens each image the way the next
/// process does. A power-safe file (account store, inbox, registry) keeps every commit whose write returned; a
/// crash-safe file (`agent.sqlite`, `ui.sqlite`) opens and holds a prefix of its commits that reaches at least its last
/// checkpoint. This is the torn-file half of BB-A29: a log restarted over pages no sync covered, at every durable
/// instant instead of three flipped headers.
@Suite(.scratchDirectory)
struct PowerLossMatrixTests {
    /// The account store, the inbox and the registry keep every commit whose write returned at every cut, under every
    /// power-loss model, and open sound (`integrity_check` ok) holding exactly a prefix of the workload's commits: the
    /// returned ones, and at most the one in flight.
    @Test(arguments: [StoreFileKind.accountStore, .inbox, .registry])
    func everyPowerCutKeepsEveryReturnedCommitOfAPowerSafeFile(_ kind: StoreFileKind) async throws {
        // Arrange
        let workload = KindWorkload(kind: kind)
        let tally = CutTally()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: KindWorkload.models) { cutCase, reading in
            tally.record(cutCase, reading)
            return workload.violations(of: cutCase, in: reading, promise: .powerSafe)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.calls >= 12)
        #expect(report.cases.count == report.cuts * KindWorkload.modelsPerCut)
        #expect(tally.lostReturnedCommits == 0)
        #expect(tally.keptInFlightCommits > 0)
        #expect(tally.lostInFlightCommits > 0)
    }

    /// `agent.sqlite` and `ui.sqlite` open sound at every cut under every model, never renamed aside once anything was
    /// checkpointed, holding a prefix of their commits that keeps everything their last checkpoint covered; commits
    /// after it may be lost, and some are.
    @Test(arguments: [StoreFileKind.agentStatus, .uiState])
    func everyPowerCutLeavesACrashSafeFileOpeningWithAPrefixOfItsCommits(_ kind: StoreFileKind) async throws {
        // Arrange
        let workload = KindWorkload(kind: kind)
        let tally = CutTally()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: KindWorkload.models) { cutCase, reading in
            tally.record(cutCase, reading)
            return workload.violations(of: cutCase, in: reading, promise: .crashSafe)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.calls >= 8)
        #expect(report.cases.count == report.cuts * KindWorkload.modelsPerCut)
        #expect(tally.lostReturnedCommits > 0)
        #expect(tally.lostCheckpointedCommits == 0)
    }

    /// The oracle can fail: judging `agent.sqlite`'s images by the power-safe promise finds the commits a cut loses
    /// after they returned (the log of a crash-safe file is not synced at commit), and names the cut after the last
    /// call.
    @Test func crashSafeFileJudgedByThePowerSafePromiseFailsTheMatrix() async throws {
        // Arrange
        let workload = KindWorkload(kind: .agentStatus)

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: { _ in [.allUnsyncedWritesLost] }) { cutCase, reading in
            workload.violations(of: cutCase, in: reading, promise: .powerSafe)
        }
        let atTheEnd = report.findings.filter { $0.description.hasPrefix("cut after the last call") }

        // Assert
        #expect(!report.findings.isEmpty)
        #expect(atTheEnd.count == 1)
        #expect(atTheEnd.first?.description.contains("holds 2 commits, the promise is 4...4") == true)
    }

    /// An operation whose calls differ between two runs (here a second commit only on the second run) makes the
    /// matrix fail before any cut: its images would not belong to the cuts.
    @Test func operationWhoseCallsDifferBetweenRunsFailsTheMatrixBeforeAnyCut() async throws {
        // Arrange
        let workload = DriftingWorkload()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: { _ in [.allUnsyncedWritesLost] }) { _, _ in [] }

        // Assert
        #expect(report.cases.isEmpty)
        #expect(report.findings.count == 1)
        guard case .runsDiffer = report.findings.first else {
            Issue.record("the drifting operation passed the dry runs: \(report.findings)")
            return
        }
    }

    /// The store-level half of the creation journal (DC 22, backbone 2.6): a power cut anywhere in
    /// `AccountStoreFile.create` leaves either no `store.sqlite`, and a new creation on the image succeeds over the
    /// leftovers, or a whole store that acquires sound, never a half-created one in place.
    @Test func powerCutDuringAccountStoreCreationLeavesNoStoreOrAWholeOne() async throws {
        // Arrange
        let workload = CreationWorkload()
        let tally = CutTally()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: KindWorkload.models) { cutCase, reading in
            tally.record(cutCase, reading)
            return CreationWorkload.violations(of: cutCase, in: reading)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.calls >= 6)
        #expect(tally.absentStores > 0)
        #expect(tally.wholeStores > 0)
    }
}

// MARK: - The per-kind workload

/// One step of a file kind's workload.
private enum KindStep: Sendable, Hashable, CustomStringConvertible {
    /// The first open: the account store's acquisition, or a shared database's creation.
    case open
    /// One commit holding one labelled row.
    case commit(String)
    /// One `PASSIVE` pass of the production background checkpointer; the next commit restarts the log.
    case passiveCheckpoint
    /// The compaction job's `TRUNCATE` (account store only).
    case truncatingCheckpoint

    /// The commit's label.
    var label: String? {
        if case .commit(let label) = self { label } else { nil }
    }

    /// Whether the step is a checkpoint, after which the file's main pages are synced.
    var isCheckpoint: Bool {
        switch self {
        case .passiveCheckpoint, .truncatingCheckpoint: true
        case .open, .commit: false
        }
    }

    /// The step as a finding names it.
    var description: String {
        switch self {
        case .open: "open"
        case .commit(let label): "commit \(label)"
        case .passiveCheckpoint: "passive checkpoint"
        case .truncatingCheckpoint: "truncating checkpoint"
        }
    }
}

/// What the next process finds in a file of one kind.
private enum KindReading: Sendable, Hashable {
    /// It opened as it was, holding these labels in commit order, with this `integrity_check` verdict.
    case opened(labels: [String], integrity: String)
    /// It was found damaged, renamed aside and recreated, holding these labels.
    case recreated(labels: [String])
    /// Opening or reading it failed (described).
    case refused(String)
}

/// Why a workload could not go on.
private enum WorkloadError: Error, CustomStringConvertible {
    /// A step that needs the open file came before the open.
    case notOpened
    /// The kind's workload has no such step.
    case notAStep(KindStep, StoreFileKind)
    /// A checkpoint pass did not copy the whole log, so no restart follows it.
    case checkpointIncomplete(PassiveCheckpointOutcome?)
    /// The TRUNCATE checkpoint was deferred.
    case truncateDeferred

    /// The error as a finding prints it.
    var description: String {
        switch self {
        case .notOpened: "a step ran before the open"
        case .notAStep(let step, let kind): "\(step) is no step of \(kind)"
        case .checkpointIncomplete(let outcome): "the passive pass did not copy the whole log: \(String(describing: outcome))"
        case .truncateDeferred: "the truncating checkpoint was deferred"
        }
    }
}

/// The workload of one file kind on its production open, write and checkpoint paths. Shared kinds hold the note
/// module (durability and the corruption policy are the kind's, not the module's).
private struct KindWorkload: PowerCutScenario {
    /// The file kind.
    let kind: StoreFileKind

    /// The labels of the workload's commits, in order.
    static let labels = ["one", "two", "three", "four"]
    /// How many images each cut builds.
    static let modelsPerCut = 3
    /// The account store's identity, the same in every run so its files are too.
    static func storeID() throws -> StoreID {
        try StoreID(bytes: Array(repeating: 0x5A, count: 16))
    }

    /// The steps: open, two commits, a passive pass, then commits that restart the log; the account store also
    /// truncates its log before the last commit.
    var steps: [KindStep] {
        switch kind {
        case .accountStore:
            [.open, .commit("one"), .commit("two"), .passiveCheckpoint, .commit("three"), .truncatingCheckpoint, .commit("four")]
        case .inbox, .registry, .agentStatus, .uiState:
            [.open, .commit("one"), .commit("two"), .passiveCheckpoint, .commit("three"), .commit("four")]
        }
    }

    /// The images of each cut: every unsynced write lost, a seeded subset lost and a torn sector, the seeds
    /// following the cut so every cut loses and tears differently.
    static func models(_ point: PowerCutPoint) -> [PowerLossModel] {
        let seed: UInt64 =
            switch point {
            case .beforeCall(let ordinal): UInt64(ordinal.value)
            case .afterLastCall: 0
            }
        return [.allUnsyncedWritesLost, .seededSubsetLost(seed: seed), .tornSector(seed: seed)]
    }

    /// An account store created from the template under the root; shared kinds start with no file, so their
    /// creation is cut too. The inbox starts in its account directory, which only the store's creation makes
    /// (`StoreFolder.accountDirectory`).
    func seed(_ root: URL) async throws {
        switch kind {
        case .accountStore:
            let fixture = try StoreFixture(rootURL: root, creation: .useExisting)
            try await StoreTemplates.createAccountStore(fixture.store, identity: try Self.storeID(), modules: fixture.modules, creator: .app)
        case .inbox:
            try FileManager.default.createDirectory(at: Self.file(of: kind, in: root).deletingLastPathComponent(), withIntermediateDirectories: true)
        case .registry, .agentStatus, .uiState:
            return
        }
    }

    /// Runs the steps on the kind's production paths.
    func operate(_ root: URL, steps: PowerCutSteps<KindStep>) async throws {
        switch kind {
        case .accountStore:
            try await operateAccountStore(root, steps: steps)
        case .inbox, .registry, .agentStatus, .uiState:
            try await operateShared(Self.file(of: kind, in: root), steps: steps)
        }
    }

    /// The account store: the writer's acquisition, probe commits, passes and the compaction's `TRUNCATE`.
    private func operateAccountStore(_ root: URL, steps: PowerCutSteps<KindStep>) async throws {
        let fixture = try StoreFixture(rootURL: root, creation: .useExisting)
        var writer: FencedWriter?
        defer { withExtendedLifetime(writer) {} }
        try await steps.perform { step in
            switch step {
            case .open:
                writer = try await fixture.writer(checkpoints: .manual)
            case .commit(let label):
                guard let writer else { throw WorkloadError.notOpened }
                try await writer.insertProbe(label: label)
            case .passiveCheckpoint:
                guard let writer else { throw WorkloadError.notOpened }
                try await Self.passivePass(fixture.store.paths.store, kind: .accountStore, grant: writer.grant)
            case .truncatingCheckpoint:
                guard let writer else { throw WorkloadError.notOpened }
                guard try await WALCheckpointer(writer: writer, profile: .host).truncate() == .truncated else {
                    throw WorkloadError.truncateDeferred
                }
            }
        }
    }

    /// A shared database: its creation by the first open, note commits and passes.
    private func operateShared(_ file: URL, steps: PowerCutSteps<KindStep>) async throws {
        let kind = kind
        var database: SharedDatabase?
        defer { withExtendedLifetime(database) {} }
        try await steps.perform { step in
            switch step {
            case .open:
                database = try await SharedDatabase.open(file, kind: kind, modules: try Self.sharedModules(), profile: .host).database
            case .commit(let label):
                guard let database else { throw WorkloadError.notOpened }
                try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, label) }
            case .passiveCheckpoint:
                try await Self.passivePass(file, kind: kind, grant: .sharedFile)
            case .truncatingCheckpoint:
                throw WorkloadError.notAStep(step, kind)
            }
        }
    }

    /// One pass of a production background checkpointer of `file` (the pass every writer schedules after its
    /// threshold), which must copy the whole log so the next commit restarts it.
    private static func passivePass(_ file: URL, kind: StoreFileKind, grant: WriteGrant) async throws {
        let checkpointer = BackgroundCheckpointer(
            file: file, kind: kind, grant: grant, profile: .host, policy: .passive(after: try CheckpointThreshold(frames: 1)))
        checkpointer.committed(.main, WALFrameCount(frames: 1))
        let history = await checkpointer.settled()
        checkpointer.stop()
        _ = await checkpointer.settled()
        guard case .copied(let pass) = history.lastPass, pass.copiedFrames == pass.logFrames else {
            throw WorkloadError.checkpointIncomplete(history.lastPass)
        }
    }

    /// What the next process finds: the account store acquired by a new owner and its probe labels read, or a shared
    /// database opened with its corruption policy and its notes read; then `integrity_check` while it is open.
    func read(_ image: URL) async -> KindReading {
        do {
            switch kind {
            case .accountStore:
                let fixture = try StoreFixture(rootURL: image, creation: .useExisting)
                let writer = try await fixture.writer(checkpoints: .manual)
                let labels = try await fixture.labels()
                let integrity = try Self.integrity(of: fixture.store.paths.store)
                await writer.release()
                return .opened(labels: labels, integrity: integrity)
            case .inbox, .registry, .agentStatus, .uiState:
                let file = Self.file(of: kind, in: image)
                let opening = try await SharedDatabase.open(file, kind: kind, modules: try Self.sharedModules(), profile: .host)
                let labels = try await opening.database.read { txn throws(StoreFailure) in try txn.query(NoteBodies.all, NoBindings()) }
                let integrity = try Self.integrity(of: file)
                switch opening {
                case .opened: return .opened(labels: labels, integrity: integrity)
                case .recreated: return .recreated(labels: labels)
                }
            }
        } catch {
            return .refused(String(describing: error))
        }
    }

    /// What the file's promise allows at `cutCase`, as violations of `reading`: a power-safe file holds every
    /// returned commit, a crash-safe one every commit its last returned checkpoint covered; either holds at most the
    /// returned commits and the one in flight, as a prefix, and opens sound.
    func violations(of cutCase: PowerCutCase<KindStep>, in reading: KindReading, promise: StoreDurability) -> [String] {
        let bounds = Self.bounds(of: cutCase, promise: promise)
        switch reading {
        case .opened(let labels, let integrity):
            var found: [String] = []
            if integrity != "ok" {
                found.append("integrity_check says \(integrity)")
            }
            if labels != Array(Self.labels.prefix(labels.count)) {
                found.append("holds \(labels), not a prefix of \(Self.labels)")
            }
            if !bounds.contains(labels.count) {
                found.append("holds \(labels.count) commits, the promise is \(bounds.lowerBound)...\(bounds.upperBound)")
            }
            return found
        case .recreated(let labels):
            guard promise == .crashSafe, bounds.lowerBound == 0, labels.isEmpty else {
                return ["renamed aside and recreated holding \(labels), the promise is \(bounds.lowerBound)...\(bounds.upperBound)"]
            }
            return []
        case .refused(let failure):
            return ["the next process cannot open it: \(failure)"]
        }
    }

    /// How many commits the file may hold at `cutCase` under `promise`.
    static func bounds(of cutCase: PowerCutCase<KindStep>, promise: StoreDurability) -> ClosedRange<Int> {
        let returned = cutCase.returned.compactMap(\.label).count
        let inFlight: Int =
            switch cutCase.progress {
            case .during(.commit): 1
            case .during, .finished: 0
            }
        let kept: Int =
            switch promise {
            case .powerSafe:
                returned
            case .crashSafe:
                cutCase.returned.lastIndex(where: \.isCheckpoint).map { cutCase.returned.prefix($0).compactMap(\.label).count } ?? 0
            }
        return kept...(returned + inFlight)
    }

    /// The file of `kind` under `root`.
    static func file(of kind: StoreFileKind, in root: URL) -> URL {
        let paths = FabricPaths(root: root)
        return switch kind {
        case .accountStore: StoreLocation(root: paths, account: StoreFixtureAccount.key).paths.store
        case .inbox: StoreLocation(root: paths, account: StoreFixtureAccount.key).paths.inbox
        case .registry: paths.registry
        case .agentStatus: paths.agentStore
        case .uiState: paths.uiStore
        }
    }

    /// The modules of the shared databases.
    static func sharedModules() throws -> SchemaModuleSet {
        try SchemaModuleSet([NoteModule.self])
    }

    /// `PRAGMA integrity_check`'s verdict on the database at `url`.
    static func integrity(of url: URL) throws -> String {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("PRAGMA integrity_check")
        _ = try statement.step()
        let verdict = statement.column(at: 0)
        return verdict == .text("ok") ? "ok" : "\(verdict)"
    }
}

/// The account `StoreFixture` uses, for the paths of a kind's file.
private enum StoreFixtureAccount {
    /// The fixture's account key.
    static var key: AccountKey {
        guard let key = try? AccountKey("0123456789abcdef0123456789abcdef") else {
            preconditionFailure("the fixture's account key is valid")
        }
        return key
    }
}

// MARK: - The creation workload

/// What the next process finds where an account store was being created.
private enum CreationReading: Sendable, Hashable {
    /// No `store.sqlite`; a new creation over what is left succeeded (or failed, described).
    case absent(recreated: String)
    /// A `store.sqlite` that a new owner acquired, with its probe labels and `integrity_check` verdict.
    case whole(labels: [String], integrity: String)
    /// A `store.sqlite` the next owner cannot acquire or read (described).
    case broken(String)
}

/// One step of the creation workload.
private enum CreationStep: Sendable, Hashable, CustomStringConvertible {
    /// `AccountStoreFile.create`: the `.creating` file built, checkpointed, closed and renamed into place.
    case create

    /// The step as a finding names it.
    var description: String { "create" }
}

/// `AccountStoreFile.create` on an empty root, cut at every call.
private struct CreationWorkload: PowerCutScenario {
    /// The one step.
    var steps: [CreationStep] { [.create] }

    /// Nothing exists before the creation.
    func seed(_ root: URL) async throws {}

    /// Creates the store on a dedicated thread, as login's store step does.
    func operate(_ root: URL, steps: PowerCutSteps<CreationStep>) async throws {
        let fixture = try StoreFixture(rootURL: root, creation: .useExisting)
        let storeID = try KindWorkload.storeID()
        try await steps.perform { _ in
            let result = await BlockingStep.run {
                Result { () throws(StoreFailure) in
                    try AccountStoreFile.create(fixture.store, identity: storeID, modules: fixture.modules, creator: .app)
                }
            }
            try result.get()
        }
    }

    /// A store in place is acquired and read; without one, a new creation runs over the leftovers.
    func read(_ image: URL) async -> CreationReading {
        let fixture: StoreFixture
        do {
            fixture = try StoreFixture(rootURL: image, creation: .useExisting)
        } catch {
            return .broken(String(describing: error))
        }
        guard FileManager.default.fileExists(atPath: fixture.store.paths.store.path(percentEncoded: false)) else {
            guard let storeID = try? KindWorkload.storeID() else {
                return .broken("no store identity")
            }
            let created = await BlockingStep.run {
                Result { () throws(StoreFailure) in
                    try AccountStoreFile.create(fixture.store, identity: storeID, modules: fixture.modules, creator: .app)
                }
            }
            switch created {
            case .success: return .absent(recreated: "ok")
            case .failure(let failure): return .absent(recreated: String(describing: failure))
            }
        }
        do {
            let writer = try await fixture.writer(checkpoints: .manual)
            let labels = try await fixture.labels()
            let integrity = try KindWorkload.integrity(of: fixture.store.paths.store)
            await writer.release()
            return .whole(labels: labels, integrity: integrity)
        } catch {
            return .broken(String(describing: error))
        }
    }

    /// Before the creation returned the store is absent (and can be created again) or whole; once it returned it
    /// is whole.
    static func violations(of cutCase: PowerCutCase<CreationStep>, in reading: CreationReading) -> [String] {
        switch (reading, cutCase.progress) {
        case (.absent(let recreated), .during):
            recreated == "ok" ? [] : ["a new creation over the leftovers failed: \(recreated)"]
        case (.absent, .finished):
            ["the store is gone although its creation returned"]
        case (.whole(let labels, let integrity), _):
            labels.isEmpty && integrity == "ok" ? [] : ["the store holds \(labels), integrity_check says \(integrity)"]
        case (.broken(let failure), _):
            ["a half-created store is in place: \(failure)"]
        }
    }
}

/// Runs a blocking store step on a thread of its own, never on the cooperative pool.
private enum BlockingStep {
    /// The result of `body`, run on a new thread.
    static func run<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
        await BlockingThread.run("power-cut.blocking", body)
    }
}

// MARK: - The matrix's self-test

/// An operation that commits once on its first run and twice on later runs.
private struct DriftingWorkload: PowerCutScenario {
    /// The runs so far.
    private let runs = RunCounter()

    /// One step.
    var steps: [KindStep] { [.open] }

    /// Nothing before the operation.
    func seed(_ root: URL) async throws {}

    /// Opens an agent database and commits once on the first run, twice afterwards.
    func operate(_ root: URL, steps: PowerCutSteps<KindStep>) async throws {
        let commits = runs.next() == 1 ? 1 : 2
        try await steps.perform { _ in
            let database = try await SharedDatabase.open(
                FabricPaths(root: root).agentStore, kind: .agentStatus, modules: try KindWorkload.sharedModules(), profile: .host
            ).database
            for index in 0..<commits {
                try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "drift \(index)") }
            }
        }
    }

    /// Never read: the matrix stops after the dry runs.
    func read(_ image: URL) async -> KindReading {
        .refused("not read")
    }
}

/// Counts runs across the matrix's calls of a scenario.
private final class RunCounter: Sendable {
    /// The count.
    private let count = Mutex(0)

    /// The number of this run, from 1.
    func next() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }
}

// MARK: - Tallies

/// What the readings of a matrix showed, beyond its findings.
private final class CutTally: Sendable {
    /// The counts.
    private let counts = Mutex(TallyCounts())

    /// Counts one judged image of a file kind.
    func record(_ cutCase: PowerCutCase<KindStep>, _ reading: KindReading) {
        guard case .opened(let labels, _) = reading else {
            return
        }
        let returned = cutCase.returned.compactMap(\.label).count
        let checkpointed = KindWorkload.bounds(of: cutCase, promise: .crashSafe).lowerBound
        counts.withLock { counts in
            if labels.count < returned {
                counts.lostReturnedCommits += 1
            }
            if labels.count < checkpointed {
                counts.lostCheckpointedCommits += 1
            }
            if case .during(.commit) = cutCase.progress {
                if labels.count > returned {
                    counts.keptInFlightCommits += 1
                } else {
                    counts.lostInFlightCommits += 1
                }
            }
        }
    }

    /// Counts one judged image of the creation.
    func record(_ cutCase: PowerCutCase<CreationStep>, _ reading: CreationReading) {
        counts.withLock { counts in
            switch reading {
            case .absent: counts.absentStores += 1
            case .whole: counts.wholeStores += 1
            case .broken: break
            }
        }
    }

    /// Images that lost a commit whose write had returned.
    var lostReturnedCommits: Int { counts.withLock { $0.lostReturnedCommits } }
    /// Images that lost a commit a returned checkpoint covered.
    var lostCheckpointedCommits: Int { counts.withLock { $0.lostCheckpointedCommits } }
    /// Images that kept the commit in flight at the cut.
    var keptInFlightCommits: Int { counts.withLock { $0.keptInFlightCommits } }
    /// Images that lost the commit in flight at the cut.
    var lostInFlightCommits: Int { counts.withLock { $0.lostInFlightCommits } }
    /// Creation images without a store in place.
    var absentStores: Int { counts.withLock { $0.absentStores } }
    /// Creation images with a whole store in place.
    var wholeStores: Int { counts.withLock { $0.wholeStores } }
}

/// The counts of a tally.
private struct TallyCounts {
    /// Images that lost a returned commit.
    var lostReturnedCommits = 0
    /// Images that lost a checkpointed commit.
    var lostCheckpointedCommits = 0
    /// Images that kept the in-flight commit.
    var keptInFlightCommits = 0
    /// Images that lost the in-flight commit.
    var lostInFlightCommits = 0
    /// Creation images without a store.
    var absentStores = 0
    /// Creation images with a whole store.
    var wholeStores = 0
}
