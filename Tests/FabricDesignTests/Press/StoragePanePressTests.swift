import AppKit
import FabricCore
import FabricPresentation
import FabricTestTime
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings › Storage in the Settings window's own layout, pressed as VoiceOver presses it (third audit ST1, ST2): an
/// account whose report could not be read says so with Try Again, which measures that account again; a choice that
/// could not be recorded says so under its checkbox.
@MainActor
@Suite(.serialized)
struct StoragePanePressTests {
    /// The unmeasured account shows its sentence and Try Again, whose press asks for that account; the failed choice's
    /// sentence shows under the other account's checkbox.
    @Test func anUnmeasuredAccountOffersTryAgainAndAFailedChoiceIsSaid() throws {
        // Arrange
        DrawnTextReader.enable()
        let unmeasured = StorageAccountFigures(account: Self.ava, store: .unmeasured)
        let failedChoice = StorageAccountFigures(
            account: Self.ben, store: .measured(StorageRetentionFacts(usedBytes: 2_048, encryptedBytes: 1_024, keepsAll: false, budgetBytes: 4_000_000_000)),
            keepFailed: true)
        let model = StorageSettingsModel(access: NoDamagedFiles(), drafts: NoDrafts(), time: ManualTimeSource().timeSource)
        var remeasured: [AccountKey] = []
        let window = SettingsPressWindow(account: Self.ava, pane: .storage) { _ in
            SettingsPaneViews.storage(model, accounts: [unmeasured, failedChoice], keepAll: { _, _ in }, remeasure: { remeasured.append($0) })
        }
        let sentence = window.shows(StorageCopy.unmeasured)
        let failure = window.shows(StorageCopy.keepFailed)
        let measuring = window.shows(StorageCopy.measuring)

        // Act
        _ = window.press(AccountFormCopy.tryAgain)
        window.close()

        // Assert
        #expect(sentence, "the window shows \(window.labels())")
        #expect(failure)
        #expect(!measuring)
        #expect(remeasured == [Self.ava.key])
    }

    /// Ava's account.
    static let ava = SettingsAccount(
        key: try! AccountKey("0123456789abcdef0123456789abcdef"), userId: try! UserId("@ava:example.org"), displayName: UserText("Ava Chen"), access: .member)
    /// Ben's account.
    static let ben = SettingsAccount(
        key: try! AccountKey("fedcba9876543210fedcba9876543210"), userId: try! UserId("@ben:example.org"), displayName: UserText("Ben Ortiz"), access: .member)
}

/// No damaged interface data.
private struct NoDamagedFiles: DamagedUIStateAccess {
    /// None.
    func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile] {
        []
    }

    /// Nothing to salvage.
    func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage {
        DraftSalvage(drafts: [], skippedRows: 0, readToTheEnd: true)
    }

    /// Nothing to remove.
    func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure) {}
}

/// No drafts to restore.
private struct NoDrafts: DraftRestoring {
    /// Never called.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome {
        .restored
    }
}
