import AppKit
import FabricAppRole
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The main window's two store failure pages after a conversation and right card were visible (C-148).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StoreFailureShellRenders {
    /// Both sizes show one reason and action, leaving the single account tile available for switching. The scene seeds the
    /// cast's corpus (Design Review's conversation and the cast's accounts), whose template the authentication dialogs of
    /// the same shard build, so it is a clone of that template rather than a corpus seeded for this test alone.
    @Test(arguments: [false, true])
    func storeFailuresReplaceTheOpenShell(newerVersion: Bool) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell")
        let name = newerVersion ? "shell-store-newer-version" : "shell-store-unavailable"
        let reason = newerVersion ? AppCopy.olderVersion : AppCopy.storeUnavailable
        let action = newerVersion ? AppCopy.quit : AppCopy.openStorageSettings

        // Act
        let result = try await DesignScene.run(seeding: [.row(.cast)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let room = try #require(corpus.manifest.rooms[.designReview])
            let session = corpus.session
            await scene.operate("store.showAccount") {
                _ = window.show(session: session, restoring: false, initialRoom: room)
            }
            await scene.show(room, in: session)
            let accounts = window.accountMenu().items.filter { $0.representedObject is String }.count
            await scene.operate("store.openRightCard") { window.split.showRightCard(true) }
            let rightCardWasOpen = window.split.isRightCardShown
            await scene.operate("store.replaceShell") {
                if newerVersion {
                    window.showNewerVersionPage(quit: {})
                } else {
                    window.showStoreUnavailable(reason, of: corpus.session.surface.account)
                }
            }
            let page = try #require(window.storePage)
            let headline = page.headlineLabel.stringValue
            let primary = page.primary?.title
            let replaced = window.toolbar.state == .hidden && window.split.listItem.isCollapsed
                && !window.split.isRightCardShown && window.shell.rail.showsOnlyTheAccount
            var outputs: [RenderOutput] = []
            for size in [DesignSize.small, .standard] {
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: name, appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            return (outputs: outputs, accountCount: accounts, rightCardWasOpen: rightCardWasOpen, replaced: replaced, headline: headline, primary: primary)
        }

        // Assert
        #expect(result.value.accountCount == 3)
        #expect(result.value.rightCardWasOpen && result.value.replaced)
        #expect(result.value.primary == action)
        #expect(result.value.outputs.count == 4)
        for output in result.value.outputs {
            let shown = output.sidecar.views.filter { $0.visibility == .shown && $0.frame.width > 0 && $0.frame.height > 0 }
            let labels = shown.map { $0.textRuns.map(\.text).joined() }
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(labels.filter { $0 == reason }.count == 1, "\(output.sidecar.render)")
            #expect(labels.filter { $0 == result.value.headline }.count == 1, "\(output.sidecar.render)")
            #expect(shown.contains { $0.accessibility?.label == action || $0.textRuns.map(\.text).joined() == action }, "\(output.sidecar.render)")
            #expect(shown.filter { $0.identifier == ShellIdentifier.railTile.rawValue }.count == 1, "\(output.sidecar.render)")
            #expect(!shown.contains { $0.identifier == ShellIdentifier.railTab.rawValue || $0.identifier == ShellIdentifier.railSpace.rawValue })
        }
    }
}
