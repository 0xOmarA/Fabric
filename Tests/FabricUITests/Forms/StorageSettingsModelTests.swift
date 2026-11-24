import FabricCore
import FabricPresentation
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// Settings › Storage's damaged interface data when the folder misbehaves (third audit ST3, ST4): a removal that worked
/// is said and its file leaves the list even when the folder cannot be listed again, and a listing or a recovery that
/// hangs ends at its limit with a sentence, the pane taking presses again.
@MainActor
struct StorageSettingsModelTests {
    /// The first kept file.
    static let first = DamagedUIFile(url: URL(filePath: "/Fabric scripted folder/ui.sqlite.corrupt-1"), name: "ui.sqlite.corrupt-1", byteCount: 4_096)
    /// The second kept file.
    static let second = DamagedUIFile(url: URL(filePath: "/Fabric scripted folder/ui.sqlite.corrupt-2"), name: "ui.sqlite.corrupt-2", byteCount: 8_192)

    /// Remove… works, then the folder cannot be read again: the pane says the file was removed and lists only the other
    /// file, never "The folder could not be read." over the removed one.
    @Test func aRemovalThatWorkedIsSaidWhenTheListCannotBeReadAgain() async {
        // Arrange
        let access = ScriptedDamagedAccess(listings: [.success([Self.first, Self.second]), .failure(.cannotList)])
        let model = StorageSettingsModel(access: access, drafts: NoRestorer(), time: ManualTimeSource().timeSource)
        model.load()
        await model.settled()

        // Act
        model.requestRemoval(of: Self.first)
        model.confirmRemoval()
        await model.settled()
        let state = model.state

        // Assert
        #expect(access.removed == [Self.first.name])
        #expect(state.notice == .removed(file: Self.first.name))
        #expect(state.files == [Self.second])
        #expect(state.activity == .idle)
    }

    /// A list that cannot be read is a failed list, not an empty one; opening Storage again lists again, and a list that
    /// worked is not read again (C-272).
    @Test func aFailedListIsListedAgainWhenStorageOpensAgain() async {
        // Arrange
        let access = ScriptedDamagedAccess(listings: [.failure(.cannotList), .success([Self.first])])
        let model = StorageSettingsModel(access: access, drafts: NoRestorer(), time: ManualTimeSource().timeSource)
        model.load()
        await model.settled()
        let failed = model.state

        // Act
        model.reloadIfListingFailed()
        await model.settled()
        let listed = model.state
        model.reloadIfListingFailed()
        await model.settled()

        // Assert
        #expect(failed.listingFailed && failed.files.isEmpty)
        #expect(listed == StorageState(files: [Self.first], activity: .idle, notice: nil))
        #expect(!listed.listingFailed)
        #expect(model.state == listed)
    }

    /// While a file is recovered or removed, its own row says so and the other rows keep their place (C-271).
    @Test func theRunningOperationIsSaidInItsFilesRow() {
        // Arrange
        let recovering = StorageActivity.recovering(Self.first)
        let removing = StorageActivity.removing(Self.second)

        // Act
        let recoveringRow = StoragePane.progress(of: recovering, on: Self.first)
        let otherRow = StoragePane.progress(of: recovering, on: Self.second)
        let removingRow = StoragePane.progress(of: removing, on: Self.second)
        let idleRow = StoragePane.progress(of: .idle, on: Self.first)

        // Assert
        #expect(recoveringRow == StorageCopy.recovering)
        #expect(otherRow == nil)
        #expect(removingRow == StorageCopy.removing)
        #expect(idleRow == nil)
    }

    /// A listing that never answers ends at its limit, not a second before: the pane says it took too long and lists
    /// nothing, and the late answer changes nothing.
    @Test func aListingThatHangsEndsAtItsLimit() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        let access = ScriptedDamagedAccess(listings: [.success([Self.first])], listingGate: release)
        let model = StorageSettingsModel(access: access, drafts: NoRestorer(), time: time.timeSource)
        model.load()
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: StorageSettingsModel.listLimit - .seconds(1))
        let before = model.state
        await time.advance(by: .seconds(1))
        let timedOut = model.state
        release.open()
        await model.settled()

        // Assert
        #expect(before.activity == .loading)
        #expect(timedOut == StorageState(files: [], activity: .idle, notice: .timedOut(.listing)))
        #expect(model.state == timedOut)
    }

    /// Recover Drafts on a file whose read never answers ends at its limit: the pane says so, keeps the file listed and
    /// takes another press.
    @Test func aRecoveryThatHangsEndsAtItsLimit() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        let access = ScriptedDamagedAccess(listings: [.success([Self.first])], salvageGate: release)
        let model = StorageSettingsModel(access: access, drafts: NoRestorer(), time: time.timeSource)
        model.load()
        await model.settled()
        model.recoverDrafts(from: Self.first)
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: StorageSettingsModel.recoveryLimit - .seconds(1))
        let before = model.state
        await time.advance(by: .seconds(1))
        let timedOut = model.state
        release.open()
        await model.settled()

        // Assert
        #expect(before.activity == .recovering(Self.first))
        #expect(timedOut == StorageState(files: [Self.first], activity: .idle, notice: .timedOut(.recovering(file: Self.first.name))))
        #expect(model.state == timedOut)
        #expect(StorageCopy.notice(.timedOut(.recovering(file: Self.first.name))).contains(Self.first.name))
    }
}

/// A folder of kept files that lists as scripted, can hold a listing or a read at a gate, and records removals.
private final class ScriptedDamagedAccess: DamagedUIStateAccess, Sendable {
    /// What the listings answer, in order; the last one repeats.
    private let listings: Mutex<[Result<[DamagedUIFile], DamagedStateFailure>]>
    /// Where the first listing waits, when given.
    private let listingGate: Gate?
    /// Where a read waits, when given.
    private let salvageGate: Gate?
    /// The names of the files removed.
    private let log = Mutex<[String]>([])

    /// A folder answering `listings`.
    init(listings: [Result<[DamagedUIFile], DamagedStateFailure>], listingGate: Gate? = nil, salvageGate: Gate? = nil) {
        self.listings = Mutex(listings)
        self.listingGate = listingGate
        self.salvageGate = salvageGate
    }

    /// The names of the files removed.
    var removed: [String] {
        log.withLock { $0 }
    }

    /// The next scripted listing, after the gate when there is one.
    func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile] {
        if let listingGate {
            await listingGate.wait()
        }
        let next = listings.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? .success([]) }
        return try next.get()
    }

    /// No drafts, after the gate when there is one.
    func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage {
        if let salvageGate {
            await salvageGate.wait()
        }
        return DraftSalvage(drafts: [], skippedRows: 0, readToTheEnd: true)
    }

    /// Records the removal.
    func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure) {
        log.withLock { $0.append(file.name) }
    }
}

/// A restorer that is never asked.
private struct NoRestorer: DraftRestoring {
    /// Restored.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome {
        .restored
    }
}
