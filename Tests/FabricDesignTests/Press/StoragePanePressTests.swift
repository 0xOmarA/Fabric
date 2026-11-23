import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings › Storage in the Settings window's own layout, pressed as VoiceOver presses it (third audit ST1): an account
/// whose report could not be read says so with Try Again, which measures that account again; an account that was read
/// shows its space and encrypted share, and nothing offers to remove messages (owner 2026-11-23).
@MainActor
@Suite(.serialized)
struct StoragePanePressTests {
    /// The unmeasured account shows its sentence and Try Again, whose press asks for that account; the measured one shows
    /// its encrypted share and no checkbox. Fails if Try Again asked nothing or a removal choice were drawn.
    @Test func anUnmeasuredAccountOffersTryAgainAndAMeasuredOneOffersNoRemoval() throws {
        // Arrange
        DrawnTextReader.enable()
        let unmeasured = StorageAccountFigures(account: Self.ava, store: .unmeasured)
        let measured = StorageAccountFigures(account: Self.ben, store: .measured(StorageRetentionFacts(usedBytes: 2_048, encryptedBytes: 1_024)))
        let model = StorageSettingsModel(access: NoDamagedFiles(), drafts: NoDrafts(), time: ManualTimeSource().timeSource)
        var remeasured: [AccountKey] = []
        let window = SettingsPressWindow(account: Self.ava, pane: .storage) { _ in
            SettingsPaneViews.storage(model, accounts: [unmeasured, measured], remeasure: { remeasured.append($0) })
        }
        let sentence = window.shows(StorageCopy.unmeasured)
        let share = window.shows(StorageCopy.encryptedShare(1_024))
        let measuring = window.shows(StorageCopy.measuring)
        let removal = window.labels().contains { $0.contains("Keep all") || $0.contains("remove older messages") }

        // Act
        _ = window.press(AccountFormCopy.tryAgain)
        window.close()

        // Assert
        #expect(sentence, "the window shows \(window.labels())")
        #expect(share)
        #expect(!measuring)
        #expect(!removal)
        #expect(remeasured == [Self.ava.key])
    }

    /// Each active main-window storage problem leads to the same C37 text and action above the first section.
    @Test(arguments: [StorageProblem.full, .corrupt, .readOnly(.first)], [NSAppearance.Name.aqua, .darkAqua])
    func storageBannerRepeatsInTheStoragePane(problem: StorageProblem, appearance: NSAppearance.Name) throws {
        // Arrange
        DrawnTextReader.enable()
        let fact = HealthBanner.storage(.unavailable(problem))
        let warning = HealthCard.of(fact, wording: HealthWording(user: Self.ava.userId))
        let model = StorageSettingsModel(access: NoDamagedFiles(), drafts: NoDrafts(), time: ManualTimeSource().timeSource)
        let actions = StorageWarningActions()
        let window = SettingsPressWindow(account: Self.ava, pane: .storage) { _ in
            SettingsPaneViews.storage(model, accounts: [], warning: warning, bannerActions: actions)
        }
        window.window.appearance = NSAppearance(named: appearance)
        defer { window.close() }

        // Act
        window.layout()
        let root = try #require(window.window.contentView)
        let banners = Self.banners(in: root)
        let banner = try #require(banners.first)
        let button = try #require(banner.buttons.first)
        let firstSection = try #require(DrawnTextReader.texts(of: window.window).first { $0.text == StorageCopy.onThisMac })
        let top = root.convert(root.bounds, to: nil).maxY
        let bannerBottom = top - banner.convert(banner.bounds, to: nil).minY
        button.performClick(nil)

        // Assert
        #expect(banners.count == 1)
        #expect(banner.kind == .warning)
        #expect(banner.titleLabel.stringValue == warning.title)
        #expect(banner.bodyLabel.stringValue == warning.body)
        #expect(banner.buttons.map(\.title) == ["Show Storage…"])
        #expect(banner.frame.width == 496)
        #expect(actions.presses == [.showSettings(.storage)])
        #expect(firstSection.frame.y > bannerBottom)
    }

    /// Traverses the mounted Settings column for the actual C37 adapter views.
    private static func banners(in view: NSView) -> [BannerCardView] {
        (view as? BannerCardView).map { [$0] } ?? view.subviews.flatMap { banners(in: $0) }
    }

    /// Ava's account.
    static let ava = SettingsAccount(
        key: try! AccountKey("0123456789abcdef0123456789abcdef"), userId: try! UserId("@ava:example.org"), displayName: UserText("Ava Chen"), access: .member)
    /// Ben's account.
    static let ben = SettingsAccount(
        key: try! AccountKey("fedcba9876543210fedcba9876543210"), userId: try! UserId("@ben:example.org"), displayName: UserText("Ben Ortiz"), access: .member)
}

/// Records the navigation invoked by a storage warning's action.
@MainActor
private final class StorageWarningActions: BannerActions {
    /// The actions in activation order.
    private(set) var presses: [BannerButton] = []

    /// Records the action carried out by the button.
    func perform(_ button: BannerButton) { presses.append(button) }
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
