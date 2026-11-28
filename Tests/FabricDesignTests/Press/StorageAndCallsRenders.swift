import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings › Storage and Settings › Calls drawn in the Settings window's own layout in the states the critics found
/// no picture of (C-280), light and dark: Storage with two accounts, with one whose report could not be read, and with
/// a damaged file kept on this Mac; Calls with the camera and microphone allowed, and before Fabric first asks for them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StorageAndCallsRenders {
    /// Mistake: Storage drawn with one measured account only (C-280): two measured accounts each show their space; an
    /// account whose report could not be read says so with Try Again beside one that was read; a damaged file this Mac
    /// keeps is listed by its name (`storage-two-accounts`, `storage-unmeasured`, `storage-damaged-file`).
    @Test func storageRendersTwoAccountsAFailedMeasureAndADamagedFile() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "settings")
        let ava = StoragePanePressTests.ava
        let ben = StoragePanePressTests.ben
        let measuredAva = StorageAccountFigures(account: ava, store: .measured(StorageRetentionFacts(usedBytes: 48_234_496, encryptedBytes: 12_582_912)))
        let measuredBen = StorageAccountFigures(account: ben, store: .measured(StorageRetentionFacts(usedBytes: 2_097_152, encryptedBytes: 1_048_576)))
        let damaged = DamagedUIFile(url: URL(filePath: "/stores/ui-state-2.sqlite"), name: "ui-state-2.sqlite", byteCount: 262_144)
        let states: [(String, [StorageAccountFigures], [DamagedUIFile], String)] = [
            ("storage-two-accounts", [measuredAva, measuredBen], [], StorageCopy.encryptedShare(1_048_576)),
            ("storage-unmeasured", [StorageAccountFigures(account: ava, store: .unmeasured), measuredBen], [], StorageCopy.unmeasured),
            ("storage-damaged-file", [measuredAva], [damaged], damaged.name),
        ]

        // Act
        var drawn: [String: [String]] = [:]
        var outputs: [RenderOutput] = []
        for (state, accounts, files, _) in states {
            let model = StorageSettingsModel(access: KeptFiles(files: files), drafts: NoRestore(), time: ManualTimeSource().timeSource)
            model.load()
            await model.settled()
            let window = SettingsPressWindow(account: ava, pane: .storage) { _ in SettingsPaneViews.storage(model, accounts: accounts) }
            for appearance in RenderSet.a.appearances {
                outputs.append(try Self.render(window, state: state, appearance: appearance, into: folder))
            }
            drawn[state] = window.labels()
            window.close()
        }

        // Assert
        #expect(outputs.count == states.count * RenderSet.a.appearances.count)
        for (state, _, _, phrase) in states {
            let words = try #require(drawn[state])
            #expect(words.contains { $0.contains(phrase) }, "\(state): \(phrase) not in \(words)")
        }
        #expect(drawn["storage-unmeasured"]?.contains(AccountFormCopy.tryAgain) == true)
        #expect(drawn["storage-two-accounts"]?.contains { $0.contains(StorageCopy.encryptedShare(12_582_912)) } == true)
    }

    /// Mistake: Calls drawn only with both permissions denied (C-280): allowed, each permission says so and no warning
    /// shows; before Fabric first needs them, each says Fabric asks when a call first needs it (`calls-allowed`,
    /// `calls-not-asked`). Nothing here asks macOS for either; the facts are given.
    @Test func callsRendersAllowedAndNotYetAskedPermissions() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "settings")
        let states: [(String, CapturePermissionState)] = [("calls-allowed", .allowed), ("calls-not-asked", .notAsked)]

        // Act
        var drawn: [String: [String]] = [:]
        var outputs: [RenderOutput] = []
        for (state, permission) in states {
            let model = SettingsLocalModel(values: .standard, actions: .inert)
            model.show(SettingsMachineFacts(cameras: [], camera: permission, microphone: permission, mediaCache: .measuring))
            let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .calls) { _ in SettingsPaneViews.calls(model) }
            for appearance in RenderSet.a.appearances {
                outputs.append(try Self.render(window, state: state, appearance: appearance, into: folder))
            }
            drawn[state] = window.labels()
            window.close()
        }

        // Assert
        #expect(outputs.count == states.count * RenderSet.a.appearances.count)
        for (state, permission) in states {
            let words = try #require(drawn[state])
            #expect(words.contains(LocalPaneCopy.permission(.camera, permission)), "\(state): \(words)")
            #expect(words.contains(LocalPaneCopy.permission(.microphone, permission)), "\(state): \(words)")
            #expect(!words.contains(LocalPaneCopy.microphoneBanner), "\(state): \(words)")
        }
    }

    /// Mistake: a damaged file's Recover Drafts and Remove… as tall as their row, their edges on the card's top and
    /// bottom border (C-280's render, 2026-11-28): beside Recover Drafts the card's border lies at least 6 pt above and
    /// below the button, light and dark.
    @Test func aDamagedFilesButtonsKeepClearOfTheCardsEdges() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "settings")
        let damaged = DamagedUIFile(url: URL(filePath: "/stores/ui-state-2.sqlite"), name: "ui-state-2.sqlite", byteCount: 262_144)
        let model = StorageSettingsModel(access: KeptFiles(files: [damaged]), drafts: NoRestore(), time: ManualTimeSource().timeSource)
        model.load()
        await model.settled()
        let ava = StorageAccountFigures(account: StoragePanePressTests.ava, store: .measured(StorageRetentionFacts(usedBytes: 48_234_496, encryptedBytes: 12_582_912)))
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .storage) { _ in
            SettingsPaneViews.storage(model, accounts: [ava])
        }
        defer { window.close() }

        // Act
        var clearances: [(above: Double, below: Double)] = []
        for appearance in RenderSet.a.appearances {
            let output = try Self.render(window, state: "storage-damaged-row", appearance: appearance, into: folder)
            let button = try #require(RenderedText.buttons(titled: StorageCopy.recover, in: output.sidecar).first)
            let pixels = try #require(PNGPixels.read(output.png, scale: 2))
            clearances.append(try Self.clearance(of: button, in: pixels))
        }

        // Assert
        #expect(clearances.count == 2)
        for clearance in clearances {
            #expect(clearance.above >= 6 && clearance.below >= 6, "\(clearances)")
        }
    }

    /// The points between `button` and the card's border above and below it, read 6 pt to the button's left, where
    /// only the card's own fill lies between them: the first pixel up and down that differs from the fill beside the
    /// button's middle is the border.
    static func clearance(of button: DesignRect, in pixels: RenderPixels) throws -> (above: Double, below: Double) {
        let scale = 2
        let x = Int((button.x - 6) * Double(scale))
        let middle = Int((button.y + button.height / 2) * Double(scale))
        let fill = try #require(pixels.colour(x: x, y: middle))
        let edge = { (step: Int) -> Int in
            var y = middle
            while let colour = pixels.colour(x: x, y: y + step), colour.deltaE(to: fill) < 2 {
                y += step
            }
            return y
        }
        let top = Double(edge(-1)) / Double(scale)
        let bottom = Double(edge(1)) / Double(scale)
        return (above: button.y - top, below: bottom - (button.y + button.height))
    }

    /// `window` in `appearance`, laid out again, rendered as `state` of the Settings surface.
    static func render(
        _ window: SettingsPressWindow, state: String, appearance: FabricTestHarness.DesignAppearance, into folder: RenderRunFolder
    ) throws -> RenderOutput {
        window.window.appearance = NSAppearance(named: RenderAppearance.name(for: appearance, contrast: .standard))
        window.layout()
        let size = DesignSize(width: Int(window.window.frame.width), height: Int(window.window.frame.height))
        let key = try RenderKey(surface: "s24", state: state, appearance: appearance, size: size)
        return try WindowRenderer.render(window.window, RenderRequest(key: key), into: folder)
    }
}

/// The damaged files a test gives Storage.
private struct KeptFiles: DamagedUIStateAccess {
    /// The files listed.
    let files: [DamagedUIFile]

    /// `files`.
    func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile] {
        files
    }

    /// Nothing to salvage.
    func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage {
        DraftSalvage(drafts: [], skippedRows: 0, readToTheEnd: true)
    }

    /// Nothing to remove.
    func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure) {}
}

/// No drafts to restore.
private struct NoRestore: DraftRestoring {
    /// Never called.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome {
        .restored
    }
}
