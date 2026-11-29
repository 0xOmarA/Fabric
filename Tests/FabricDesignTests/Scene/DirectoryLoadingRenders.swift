import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

extension FormsRenders {
    /// Browse Public Rooms while its first read is on its way (C-159: the first-read loading had no render), light and
    /// dark in the conversation card: the title, "on example.org" and the address band, with skeleton rows where the
    /// list will be and nothing else; the model is searching and has listed nothing.
    @Test func directoryFirstReadRendersItsLoadingRows() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let held = HeldReportCalls()

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, _ in
            let window = try #require(scene.composition.window)
            let access = AccountCapabilities(access: .member, versions: .unknown(.notYetLoaded))
            let model = DirectoryModel(directory: HeldDirectory(held: held), capabilities: LiveCapabilities(access), time: scene.time.timeSource)
            await scene.operate("scene.browse") {
                let page = DirectoryPageController(model: model, server: "example.org")
                page.openPreview = { _ in }
                window.slots.fill(.overlay, with: page)
            }
            await held.arrival()
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s16", state: "directory-loading", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let state = model.state
            await scene.operate("scene.closeBrowse") {
                window.slots.clear(.overlay)
            }
            await held.release()
            return (outputs, state)
        }

        // Assert
        let (outputs, state) = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        #expect(state.activity == .searching && state.rooms.isEmpty, "\(state.activity)")
        for output in outputs {
            let words = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
            #expect(RenderedText.contains("Browse Public Rooms", in: words), "\(words)")
            #expect(RenderedText.contains("on example.org", in: words), "\(words)")
            #expect(!RenderedText.contains("No Public Rooms", in: words), "\(words)")
        }
    }
}

/// A directory whose every search is held until `held` is released, then answers an empty page; nothing joins.
struct HeldDirectory: RoomDirectorySearching {
    /// The hold every search waits at.
    let held: HeldReportCalls

    /// Held, then an empty page.
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
        await held.hold()
        return .page(DirectoryPage(rooms: [], nextBatch: nil))
    }

    /// Refused: the render never joins.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
        .failed(.connection(.offline))
    }
}
