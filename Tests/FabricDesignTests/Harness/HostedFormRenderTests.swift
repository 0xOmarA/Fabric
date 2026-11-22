import AppKit
import FabricAccount
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A render draws what a hosted SwiftUI form's model holds at the render (DESIGN.md 5.4 steps 3 and 4), however short
/// the time since the model changed: the forms of every surface W14.3 to W14.18 render are SwiftUI inside
/// `NSHostingController`, and their words are read from the sidecar's text runs and drawn text (`RenderedText`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HostedFormRenderTests {
    /// The production directory form, rendered once and then changed by its model in the same turn of the main actor (a
    /// guest's search with terms, which the model refuses at once with its notice), renders what its model holds at each
    /// render: both renders are at the size the form fits its window to, and the words of
    /// `GuestCopy.needsFullAccount(.searchDirectory)` are drawn in the render after the change (a text run or drawn text
    /// of its sidecar, with ink in its frame) and not in the one before. Hosted SwiftUI applies the window size its controller asks for when Core Animation next commits; without
    /// the flush of `WindowRenderer.settle` a render taken before that commit draws the window as it was, here the 1440
    /// by 900 frame the render set a moment before, with the form floating in it (row 18's directory form failed one
    /// run in 16 this way), and the size expectations fail. The words check fails when the form draws no notice.
    @Test
    func hostedFormRendersWhatItsModelHoldsRightAfterItChanged() async throws {
        // Arrange
        let folder = RenderRunFolder(url: try TestScratch.newFolder(named: "hosted-form"))
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        let model = DirectoryModel(directory: UnusedDirectory(), capabilities: guest, time: ManualTimeSource().timeSource)
        let page = DirectoryPageController(model: model, server: "", placement: .window(CGSize(width: 820, height: 640)))
        let window = NSWindow(contentViewController: page)
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        let notice = GuestCopy.needsFullAccount(.searchDirectory)
        let fitted = window.frameRect(forContentRect: NSRect(origin: .zero, size: try #require(window.contentViewController).view.fittingSize)).size
        let formSize = DesignSize(width: Int(fitted.width.rounded()), height: Int(fitted.height.rounded()))
        let before = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "form-before", appearance: .light)), into: folder)

        // Act
        model.search(text: "ridge", server: nil)
        let after = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "form-after", appearance: .light)), into: folder)

        // Assert
        #expect(model.state.notice == .needsFullAccount(.searchDirectory))
        #expect(formSize != DesignSize.standard)
        #expect(before.sidecar.render.size == formSize, "\(before.sidecar.render.size) against the form's \(formSize)")
        #expect(after.sidecar.render.size == formSize, "\(after.sidecar.render.size) against the form's \(formSize)")
        #expect(after.criticPixels.width == formSize.width * WindowRenderer.scale)
        #expect(RenderedText.frames(of: notice, in: before.sidecar).isEmpty, "\(RenderedText.texts(in: before.sidecar))")
        let drawn = RenderedText.frames(of: notice, in: after.sidecar)
        #expect(!drawn.isEmpty, "\(notice) not drawn in \(RenderedText.texts(in: after.sidecar))")
        for frame in drawn {
            #expect(InkMeasure.colours(in: frame, of: after.criticPixels) > 2, "the notice at \(frame) is blank")
        }
    }
}

/// A directory the fixture form never reaches: a guest's search with terms is refused before any request.
private struct UnusedDirectory: RoomDirectorySearching {
    /// An empty last page.
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
        .page(DirectoryPage(rooms: [], nextBatch: nil))
    }

    /// Nothing is sent.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
        .needsInvitation
    }
}
