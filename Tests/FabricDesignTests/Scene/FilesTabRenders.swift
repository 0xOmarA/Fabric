import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation header's Files tab in the production main window over the design corpus (DESIGN.md 3.13.8, 3.7.3):
/// Design Review holds Maya's three photos, Priya's seven, Ben's image, Chloé's PDF and Bob's voice note. With the Files
/// tab chosen, the window renders in light and dark with Photos & Videos' eleven tiles, each drawing its thumbnail, then
/// with Documents' two rows; the header draws its four tabs with Files chosen.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabRenders {
    /// Each appearance of set A renders the window with the Files tab chosen, on Photos & Videos and on Documents, each
    /// PNG beside its sidecar: the tiles are drawn in the card below the header's four tabs, Files the chosen one, and the
    /// Documents render draws both file names.
    @Test func filesTabRendersInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "files-tab")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the Design Review header") { window.shownFacts?.room == room }
            window.header.select(.files)
            try await scene.settle("the Files tab") { window.filesTab != nil }
            window.filesTab?.choose(FilesTabSegment.photosAndVideos)
            try await scene.settle("the eleven photos drawn") {
                guard let tab = window.filesTab, tab.shownEntries.count == 11 else {
                    return false
                }
                tab.view.layoutSubtreeIfNeeded()
                let loaded = tab.shownEntries.compactMap { tab.drawsThumbnail($0.id) }
                return !loaded.isEmpty && loaded.allSatisfy { $0 }
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "design-review-files-photos", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            window.filesTab?.choose(FilesTabSegment.documents)
            try await scene.settle("the two documents listed") { window.filesTab?.shownEntries.count == 2 }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "design-review-files-documents", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == 2 * RenderSet.a.appearances.count)
        for (index, output) in outputs.enumerated() {
            #expect(FileManager.default.fileExists(atPath: output.png.path) && FileManager.default.fileExists(atPath: output.sidecarURL.path))
            let views = output.sidecar.views
            let tabs = views.filter { $0.className.hasSuffix(".HeaderTabButton") }.map { $0.textRuns.map(\.text).joined() }
            #expect(tabs.contains { $0.hasPrefix("Messages") } && tabs.contains { $0.hasPrefix("Threads") } && tabs.contains { $0.hasPrefix("Pins") }, "\(tabs)")
            #expect(tabs.contains { $0.hasPrefix("Files") }, "\(output.sidecar.render): \(tabs)")
            if index < RenderSet.a.appearances.count {
                let tiles = views.filter { $0.className.contains("FilePreviewTile") }
                #expect(tiles.count >= 4, "\(output.sidecar.render): \(tiles.count) tiles")
            } else {
                let words = views.flatMap(\.textRuns).map(\.text).joined(separator: " ")
                #expect(words.contains("header-spec.pdf") && words.contains("voice-note.wav"), "\(output.sidecar.render)")
            }
        }
    }
}
