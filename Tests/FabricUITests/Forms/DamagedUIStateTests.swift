import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// A draft restorer that answers per draft and records what it was handed.
final class ScriptedDraftRestorer: DraftRestoring, Sendable {
    /// The answer for each draft, by the order it arrives; later drafts get `.restored`.
    private let answers: [DraftRestoreOutcome]
    /// The drafts handed over, in order.
    private let handed = Mutex<[SalvagedDraft]>([])

    /// A restorer answering `answers` in order.
    init(answers: [DraftRestoreOutcome] = []) {
        self.answers = answers
    }

    /// The drafts handed over so far.
    var drafts: [SalvagedDraft] {
        handed.withLock { $0 }
    }

    /// Records the draft and answers.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome {
        let index = handed.withLock { drafts -> Int in
            drafts.append(draft)
            return drafts.count - 1
        }
        return index < answers.count ? answers[index] : .restored
    }
}

/// Settings → Storage and the damaged `ui.sqlite` (ES 1.8.14, attack R1-IC-15).
@Suite(.scratchDirectory)
@MainActor
struct DamagedUIStateTests {
    /// Two accounts of the scenarios.
    private static let first = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The second account.
    private static let second = try! AccountKey("fedcba9876543210fedcba9876543210")

    /// A draft row of `account` in the hex-text encoding.
    private static func row(_ account: AccountKey, room: String, thread: String, document: [UInt8]) -> DraftRow {
        DraftRow(account: Array(account.rawValue.utf8), room: room, thread: thread, document: document)
    }

    /// The three drafts of the scenarios, each with a sealed document that is not text.
    private static let seeded: [DraftRow] = [
        row(first, room: "!lobby:example.org", thread: "main", document: [0xDE, 0xAD, 0xBE, 0xEF, 0x01]),
        row(first, room: "!lobby:example.org", thread: "thread:$root1", document: [0x00, 0xFF, 0x80]),
        row(second, room: "!ops:example.org", thread: "main", document: Array(repeating: 0xAB, count: 300)),
    ]

    /// A fresh data root with its paths.
    private static func root() throws -> FabricPaths {
        FabricPaths(root: try TestScratch.newFolder(named: "data"))
    }

    /// Opens `ui.sqlite` the way the app does and reports what happened.
    private static func openUIState(_ paths: FabricPaths) async throws -> SharedDatabaseOpening {
        try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: try SchemaModuleSet([UIStateModule.self]), profile: .host)
    }

    /// The digest of the file the app renamed aside, absent when it renamed none.
    private static func asideDigest(_ opening: SharedDatabaseOpening) throws -> String? {
        if case .recreated(_, let aside) = opening {
            return try UIStateFiles.digest(of: aside)
        }
        return nil
    }

    /// Waits for the pane to be idle with a notice or a listing after `activity` ran.
    private static func settled(_ model: StorageSettingsModel) async -> StorageState {
        await awaitState(of: model) { if case .idle = $0.activity { true } else { false } }
    }

    /// A damaged `ui.sqlite` with background delivery switched off in the registry: the app renames the file aside and
    /// starts with an empty one, the preference and the registry are untouched, the drafts are recovered from the kept
    /// file, and removing the kept file takes only that file (R1-IC-15).
    @Test(.timeLimit(.minutes(1))) func damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts() async throws {
        // Arrange
        let paths = try Self.root()
        try UIStateFiles.createRegistry(at: paths.registry, backgroundDelivery: .off)
        try UIStateFiles.createUIState(at: paths.uiStore, drafts: Self.seeded)
        try UIStateFiles.damagePage(3, of: paths.uiStore)
        let damagedDigest = try UIStateFiles.digest(of: paths.uiStore)
        let registryDigest = try UIStateFiles.digest(of: paths.registry)
        let restorer = ScriptedDraftRestorer()
        let model = StorageSettingsModel(access: FileDamagedUIStateAccess(root: paths.root), drafts: restorer)

        // Act
        let opening = try await Self.openUIState(paths)
        let asideDigest = try Self.asideDigest(opening)
        model.load()
        let listed = await Self.settled(model)
        let file = try #require(listed.files.first)
        model.recoverDrafts(from: file)
        let recovered = await awaitState(of: model) { $0.notice != nil && $0.activity == .idle }
        model.requestRemoval(of: file)
        let asked = model.state.activity
        model.confirmRemoval()
        let removed = await awaitState(of: model) { $0.files.isEmpty && $0.activity == .idle }

        // Assert
        guard case .recreated(_, let aside) = opening else {
            Issue.record("the damaged ui.sqlite was not renamed aside")
            return
        }
        #expect(aside.lastPathComponent == "ui.sqlite.corrupt-1")
        #expect(listed.files.map(\.name) == ["ui.sqlite.corrupt-1"])
        #expect(asideDigest == damagedDigest)
        #expect(
            recovered.notice
                == .recovered(
                    file: "ui.sqlite.corrupt-1",
                    DraftRecoveryReport(restored: 3, couldNotUnseal: 0, couldNotStore: 0, skippedRows: 0, readToTheEnd: true)))
        #expect(Set(restorer.drafts.map(\.sealedDocument)) == Set(Self.seeded.map(\.document)))
        #expect(Set(restorer.drafts.map(\.account)) == [Self.first, Self.second])
        #expect(restorer.drafts.contains { $0.thread == .thread(rootEvent: "$root1") && $0.room == "!lobby:example.org" })
        #expect(asked == .confirmingRemoval(file))
        #expect(removed.notice == .removed(file: "ui.sqlite.corrupt-1"))
        #expect(FileManager.default.fileExists(atPath: paths.uiStore.path(percentEncoded: false)))
        #expect(try UIStateFiles.digest(of: paths.registry) == registryDigest)
        #expect(try UIStateFiles.backgroundDelivery(at: paths.registry) == .off)
    }

    /// Recovery reads the kept file without changing it, so it can be repeated, and a refused removal keeps it.
    @Test(.timeLimit(.minutes(1))) func recoveryLeavesTheKeptFileUnchangedAndDecliningRemovalKeepsIt() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        try UIStateFiles.createUIState(at: kept, drafts: Self.seeded)
        let before = try UIStateFiles.digest(of: kept)
        let model = StorageSettingsModel(access: FileDamagedUIStateAccess(root: paths.root), drafts: ScriptedDraftRestorer())
        model.load()
        let file = try #require(await Self.settled(model).files.first)

        // Act
        model.recoverDrafts(from: file)
        _ = await awaitState(of: model) { $0.notice != nil && $0.activity == .idle }
        model.recoverDrafts(from: file)
        let again = await awaitState(of: model) { $0.notice != nil && $0.activity == .idle }
        model.requestRemoval(of: file)
        model.cancelRemoval()

        // Assert
        #expect(try UIStateFiles.digest(of: kept) == before)
        #expect(model.state.files == [file])
        #expect(model.state.activity == .idle)
        guard case .recovered(_, let report)? = again.notice else {
            Issue.record("the second recovery must report")
            return
        }
        #expect(report.restored == 3)
    }

    /// Each draft's outcome is counted: restored, not unsealable, not storable.
    @Test(.timeLimit(.minutes(1))) func recoveryReportCountsEachDraftsOutcome() async throws {
        // Arrange
        let paths = try Self.root()
        try UIStateFiles.createUIState(at: paths.root.appending(path: "ui.sqlite.corrupt-2", directoryHint: .notDirectory), drafts: Self.seeded)
        let restorer = ScriptedDraftRestorer(answers: [.restored, .couldNotUnseal, .couldNotStore])
        let model = StorageSettingsModel(access: FileDamagedUIStateAccess(root: paths.root), drafts: restorer)
        model.load()
        let file = try #require(await Self.settled(model).files.first)

        // Act
        model.recoverDrafts(from: file)
        let state = await awaitState(of: model) { $0.notice != nil && $0.activity == .idle }

        // Assert
        #expect(
            state.notice
                == .recovered(
                    file: "ui.sqlite.corrupt-2",
                    DraftRecoveryReport(restored: 1, couldNotUnseal: 1, couldNotStore: 1, skippedRows: 0, readToTheEnd: true)))
    }

    /// Damage that stops the read keeps every draft before it and says the end was not reached.
    @Test func damageInTheLastPageKeepsEarlierDraftsAndReportsTheStop() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        let many = (0..<120).map { Self.row(Self.first, room: "!room\($0):example.org", thread: "main", document: Array(repeating: UInt8($0), count: 200)) }
        try UIStateFiles.createUIState(at: kept, drafts: many)
        try UIStateFiles.damagePage(try UIStateFiles.rightmostChild(ofInteriorPage: 2, in: kept), of: kept)
        let access = FileDamagedUIStateAccess(root: paths.root)
        let file = try #require(try await access.damagedFiles().first)

        // Act
        let salvage = try await access.salvageDrafts(from: file)

        // Assert
        #expect(!salvage.readToTheEnd)
        #expect(salvage.drafts.count > 0)
        #expect(salvage.drafts.count < many.count)
        #expect(salvage.drafts.allSatisfy { $0.account == Self.first })
    }

    /// Rows that are not drafts Fabric understands are skipped and counted; both encodings of an account key are read.
    @Test func foreignRowsAreSkippedAndBothAccountEncodingsAreRead() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        let raw = (0..<16).map { UInt8($0) }
        let rows = [
            DraftRow(account: raw, room: "!a:example.org", thread: "main", document: [1]),
            DraftRow(account: Array("not an account key".utf8), room: "!b:example.org", thread: "main", document: [2]),
            Self.row(Self.first, room: "!c:example.org", thread: "weird", document: [3]),
            Self.row(Self.second, room: "!d:example.org", thread: "main", document: [4]),
        ]
        try UIStateFiles.createUIState(at: kept, drafts: rows)
        let access = FileDamagedUIStateAccess(root: paths.root)
        let file = try #require(try await access.damagedFiles().first)

        // Act
        let salvage = try await access.salvageDrafts(from: file)

        // Assert
        #expect(salvage.skippedRows == 2)
        #expect(salvage.readToTheEnd)
        #expect(salvage.drafts.map(\.sealedDocument).sorted { $0[0] < $1[0] } == [[1], [4]])
        #expect(salvage.drafts.contains { $0.account.rawValue == "000102030405060708090a0b0c0d0e0f" })
    }

    /// A file that is not a database fails with a typed reason instead of reading garbage.
    @Test func fileThatIsNotADatabaseFailsTyped() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        try Data(repeating: 0x41, count: 8192).write(to: kept)
        let access = FileDamagedUIStateAccess(root: paths.root)
        let file = try #require(try await access.damagedFiles().first)

        // Act
        let failure = await #expect(throws: DamagedStateFailure.self) {
            _ = try await access.salvageDrafts(from: file)
        }

        // Assert
        #expect(failure == .notADatabase)
    }

    /// Removal needs the consent for exactly this subject and a file of this name in the data root.
    @Test func removalRefusesAWrongConsentAndAForeignFile() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        try Data([1]).write(to: kept)
        let foreign = paths.root.appending(path: "registry.sqlite", directoryHint: .notDirectory)
        try Data([2]).write(to: foreign)
        let access = FileDamagedUIStateAccess(root: paths.root)
        let file = try #require(try await access.damagedFiles().first)

        // Act
        let wrongConsent = await #expect(throws: DamagedStateFailure.self) {
            try await access.remove(file, consent: DestructiveConsent(confirming: .mediaCache))
        }
        let foreignFile = await #expect(throws: DamagedStateFailure.self) {
            try await access.remove(
                DamagedUIFile(url: foreign, name: "registry.sqlite", byteCount: 1), consent: DestructiveConsent(confirming: .damagedInterfaceState))
        }

        // Assert
        #expect(wrongConsent == .cannotRemove)
        #expect(foreignFile == .cannotRemove)
        #expect(FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: foreign.path(percentEncoded: false)))
    }

    /// Only the kept ui files are listed: the live file, the other databases and their companions are not.
    @Test func onlyKeptDamagedUIFilesAreListed() async throws {
        // Arrange
        let paths = try Self.root()
        for name in ["ui.sqlite", "registry.sqlite", "ui.sqlite.corrupt-2", "ui.sqlite.corrupt-1", "ui.sqlite.corrupt-1-wal", "ui.sqlite.corrupt-1-shm", "agent.sqlite.corrupt-1"] {
            try Data([1, 2, 3]).write(to: paths.root.appending(path: name, directoryHint: .notDirectory))
        }

        // Act
        let files = try await FileDamagedUIStateAccess(root: paths.root).damagedFiles()

        // Assert
        #expect(files.map(\.name) == ["ui.sqlite.corrupt-1", "ui.sqlite.corrupt-2"])
        #expect(files.map(\.byteCount) == [3, 3])
    }
}
