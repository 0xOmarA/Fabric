import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// N28M-20: a file whose original the server answers 404 M_NOT_FOUND is gone, and the Files tab says so where the person
/// would act on it. Once a fetch of it met that answer, its menu's Save… and Share and its bar's Save… are off and say
/// "This file is no longer on the server.", as the viewer does, instead of offering actions that can only fail again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabGoneFileTests {
    /// Mistake: after the server said the file is gone, the tab still offers Save… and Share as if it could fetch it.
    @Test func aFileTheServerNoLongerHasOffersNoSaveOrShare() async throws {
        // Arrange
        let message = Self.goneFile()
        let notFound = [UInt8](#"{"errcode":"M_NOT_FOUND","error":"Not found"}"#.utf8)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/gone", status: 404, bytes: notFound)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/gone", status: 404, bytes: notFound)
        }
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 1 }
        open.window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        let id = try EventId("$gone:fabric.test")
        let entry = try #require(tab.shownEntries.first { $0.id == id })
        let frame = try #require(tab.windowFrame(of: id))
        tab.hover.pointerSource = { CGPoint(x: frame.midX, y: frame.midY) }
        tab.hover.recompute(.move)
        let offeredBefore = Self.saveItem(in: tab.mediaMenu(for: entry))?.isEnabled

        // Act
        let save = try #require(tab.barButton(.save, on: id))
        save.performClick(nil)
        await open.scene.settle { Self.saveItem(in: tab.mediaMenu(for: entry))?.subtitle == L10n.mediaOpenGone() }
        let menu = tab.mediaMenu(for: entry)
        let saveItem = Self.saveItem(in: menu)
        let share = menu.items.first { $0.title == StandInSharing.title }
        let barSave = tab.barButton(.save, on: id)
        let downloads = open.scene.transport.paths.filter { $0.contains("/download/fabric.test/gone") }
        await open.close()

        // Assert
        #expect(offeredBefore == true, "before any fetch the tab cannot know the file is gone")
        #expect(saveItem?.isEnabled == false && saveItem?.subtitle == L10n.mediaOpenGone())
        #expect(share?.isEnabled == false && share?.subtitle == L10n.mediaOpenGone())
        #expect(barSave?.isEnabled == false && barSave?.toolTip == L10n.mediaOpenGone())
        #expect(downloads.count == 1, "one fetch met the answer: \(downloads)")
    }

    /// The document `gone.txt`, whose original the scene's server no longer has.
    static func goneFile() -> SceneMessage {
        FilesTabCompositionTests.message(
            "$gone:fabric.test", #"{"msgtype":"m.file","body":"gone.txt","url":"mxc://fabric.test/gone","info":{"mimetype":"text/plain","size":12}}"#,
            at: 300)
    }

    /// The menu's Save… item.
    static func saveItem(in menu: NSMenu) -> NSMenuItem? {
        menu.items.first { $0.title == L10n.filesTabSave() }
    }
}
