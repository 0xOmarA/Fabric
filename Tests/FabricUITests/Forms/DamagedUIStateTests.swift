import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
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
    nonisolated private static let first = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The second account.
    nonisolated private static let second = try! AccountKey("fedcba9876543210fedcba9876543210")

    /// A draft row of `account` in the hex-text encoding.
    nonisolated private static func row(_ account: AccountKey, room: String, thread: String, document: [UInt8]) -> DraftRow {
        DraftRow(account: Array(account.rawValue.utf8), room: room, thread: thread, document: document)
    }

    /// The three drafts of the scenarios, each with a sealed document that is not text.
    nonisolated private static let seeded: [DraftRow] = [
        row(first, room: "!lobby:example.org", thread: "main", document: [0xDE, 0xAD, 0xBE, 0xEF, 0x01]),
        row(first, room: "!lobby:example.org", thread: "thread:$root1", document: [0x00, 0xFF, 0x80]),
        row(second, room: "!ops:example.org", thread: "main", document: Array(repeating: 0xAB, count: 300)),
    ]

    /// The drafts of the 120-row file before the right-most leaf of interior page 2: SQLite fills 4 KiB pages of
    /// 200-byte documents in key order, so the count is fixed by the insert order and the page size.
    nonisolated private static let draftsBeforeTheDamagedLeaf = 106

    /// A fresh data root with its paths.
    nonisolated private static func root() throws -> FabricPaths {
        FabricPaths(root: try TestScratch.newFolder(named: "data"))
    }

    /// Opens `ui.sqlite` the way the app does and reports what happened.
    private static func openUIState(_ paths: FabricPaths) async throws -> SharedDatabaseOpening {
        try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: try SchemaModuleSet([UIStateModule.self]), profile: .host)
    }

    /// The digest of the file the app renamed aside, absent when it renamed none.
    private static func asideDigest(_ opening: SharedDatabaseOpening) async throws -> String? {
        if case .recreated(_, let aside) = opening {
            return try await UIStateFiles.digest(of: aside)
        }
        return nil
    }

    /// A damaged `ui.sqlite` with background delivery switched off in the registry: the app renames the file aside and
    /// starts with an empty one, the preference and the registry are untouched, the drafts are recovered from the kept
    /// file, and removing the kept file takes only that file (R1-IC-15).
    @Test func damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts() async throws {
        // Arrange
        let paths = try Self.root()
        try await UIStateFiles.createRegistry(at: paths.registry, backgroundDelivery: .off)
        try await UIStateFiles.createUIState(at: paths.uiStore, drafts: Self.seeded)
        try await UIStateFiles.damagePage(3, of: paths.uiStore)
        let damagedDigest = try await UIStateFiles.digest(of: paths.uiStore)
        let registryDigest = try await UIStateFiles.digest(of: paths.registry)
        let restorer = ScriptedDraftRestorer()
        let model = StorageSettingsModel(access: FileDamagedUIStateAccess(root: paths.root), drafts: restorer, time: ManualTimeSource().timeSource)

        // Act
        let opening = try await Self.openUIState(paths)
        let asideDigest = try await Self.asideDigest(opening)
        model.load()
        await model.settled()
        let listed = model.state
        let file = try #require(listed.files.first)
        model.recoverDrafts(from: file)
        await model.settled()
        let recovered = model.state
        model.requestRemoval(of: file)
        let asked = model.state.activity
        model.confirmRemoval()
        await model.settled()
        let removed = model.state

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
        #expect(removed.files.isEmpty)
        #expect(removed.activity == .idle)
        #expect(!FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: paths.uiStore.path(percentEncoded: false)))
        #expect(try await UIStateFiles.digest(of: paths.registry) == registryDigest)
        #expect(try await UIStateFiles.backgroundDelivery(at: paths.registry) == .off)
    }

    /// Recovery reads the kept file without changing it, so it can be repeated, and a refused removal keeps it.
    @Test func recoveryLeavesTheKeptFileUnchangedAndDecliningRemovalKeepsIt() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        try await UIStateFiles.createUIState(at: kept, drafts: Self.seeded)
        let before = try await UIStateFiles.digest(of: kept)
        let model = StorageSettingsModel(access: FileDamagedUIStateAccess(root: paths.root), drafts: ScriptedDraftRestorer(), time: ManualTimeSource().timeSource)
        model.load()
        await model.settled()
        let file = try #require(model.state.files.first)

        // Act
        model.recoverDrafts(from: file)
        await model.settled()
        model.recoverDrafts(from: file)
        await model.settled()
        let again = model.state
        model.requestRemoval(of: file)
        model.cancelRemoval()

        // Assert
        #expect(try await UIStateFiles.digest(of: kept) == before)
        #expect(model.state.files == [file])
        #expect(model.state.activity == .idle)
        guard case .recovered(_, let report)? = again.notice else {
            Issue.record("the second recovery must report")
            return
        }
        #expect(report.restored == 3)
    }

    /// Each draft's outcome is counted: restored, not unsealable, not storable.
    @Test func recoveryReportCountsEachDraftsOutcome() async throws {
        // Arrange
        let paths = try Self.root()
        try await UIStateFiles.createUIState(at: paths.root.appending(path: "ui.sqlite.corrupt-2", directoryHint: .notDirectory), drafts: Self.seeded)
        let restorer = ScriptedDraftRestorer(answers: [.restored, .couldNotUnseal, .couldNotStore])
        let model = StorageSettingsModel(access: FileDamagedUIStateAccess(root: paths.root), drafts: restorer, time: ManualTimeSource().timeSource)
        model.load()
        await model.settled()
        let file = try #require(model.state.files.first)

        // Act
        model.recoverDrafts(from: file)
        await model.settled()
        let state = model.state

        // Assert
        #expect(
            state.notice
                == .recovered(
                    file: "ui.sqlite.corrupt-2",
                    DraftRecoveryReport(restored: 1, couldNotUnseal: 1, couldNotStore: 1, skippedRows: 0, readToTheEnd: true)))
    }

    /// Damage that stops the read keeps every draft before it and says the end was not reached: the read walks the
    /// table in key order, so the drafts kept are exactly the first ones in key order, up to the damaged last leaf.
    @Test @concurrent func damageInTheLastPageKeepsEarlierDraftsAndReportsTheStop() async throws {
        // Arrange
        let paths = try Self.root()
        let kept = paths.root.appending(path: "ui.sqlite.corrupt-1", directoryHint: .notDirectory)
        let many = (0..<120).map { Self.row(Self.first, room: "!room\($0):example.org", thread: "main", document: Array(repeating: UInt8($0), count: 200)) }
        try await UIStateFiles.createUIState(at: kept, drafts: many)
        try await UIStateFiles.damagePage(try await UIStateFiles.rightmostChild(ofInteriorPage: 2, in: kept), of: kept)
        let access = FileDamagedUIStateAccess(root: paths.root)
        let file = try #require(try await access.damagedFiles().first)

        // Act
        let salvage = try await access.salvageDrafts(from: file)

        // Assert
        let keyOrder = many.map(\.room).sorted()
        #expect(!salvage.readToTheEnd)
        #expect(salvage.drafts.count == Self.draftsBeforeTheDamagedLeaf)
        #expect(salvage.drafts.map(\.room) == Array(keyOrder.prefix(Self.draftsBeforeTheDamagedLeaf)))
        #expect(salvage.drafts.allSatisfy { $0.account == Self.first })
        #expect(salvage.drafts.allSatisfy { $0.thread == .main })
    }

    /// Rows that are not drafts Fabric understands are skipped and counted; both encodings of an account key are read.
    @Test @concurrent func foreignRowsAreSkippedAndBothAccountEncodingsAreRead() async throws {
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
        try await UIStateFiles.createUIState(at: kept, drafts: rows)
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
    @Test @concurrent func fileThatIsNotADatabaseFailsTyped() async throws {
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
    @Test @concurrent func removalRefusesAWrongConsentAndAForeignFile() async throws {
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
    @Test @concurrent func onlyKeptDamagedUIFilesAreListed() async throws {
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
