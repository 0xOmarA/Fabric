import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation header's Pins tab in the production main window over the design corpus (DESIGN.md 3.13.7, 3.7.3):
/// the Design Review room pins Ben's toolbar message and Priya's code block. With the Pins tab chosen, the window renders
/// in light and dark with the two pinned messages as cards in the list's order, each holding its message drawn by the
/// transcript's row, and the header's Pins tab drawing its count.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PinsTabRenders {
    /// The words of the two pinned messages, in the pinned list's order.
    static let pinnedWords = ["The toolbar items line up with the cards now.", "Here is the inset I used:"]

    /// Each appearance of set A renders the window with the Pins tab chosen, each PNG beside its sidecar; the sidecar
    /// draws the two pinned messages' words, Ben's above Priya's, inside the cards, and the Pins tab's label with its count.
    @Test func pinsTabRendersInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "pins-tab")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the Design Review header") { window.header.content?.conversation == room.rawValue }
            window.header.select(.pins)
            try await scene.settle("the two pinned messages drawn") {
                window.pinsTab?.shownCards.count == 2 && window.pinsTab?.shownCards.allSatisfy { !$0.row.drawnLines.isEmpty } == true
                    && window.header.pinCount == 2
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "design-review-pins", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path) && FileManager.default.fileExists(atPath: output.sidecarURL.path))
            let views = output.sidecar.views
            let cards = views.filter { $0.className.hasSuffix(".PinCardView") }.sorted { $0.frame.y < $1.frame.y }
            #expect(cards.count == 2, "\(output.sidecar.render)")
            let tops = Self.pinnedWords.map { words in
                views.first { view in view.textRuns.contains { $0.text.contains(words) } }?.frame.y
            }
            #expect(tops.allSatisfy { $0 != nil }, "\(output.sidecar.render): \(tops)")
            if let first = tops[0], let second = tops[1] {
                #expect(first < second, "\(output.sidecar.render)")
            }
            let pinsLabel = views.first { $0.className.hasSuffix(".HeaderTabButton") && $0.textRuns.map(\.text).joined().hasPrefix("Pins") }
            #expect(pinsLabel?.textRuns.map(\.text).joined() == "Pins\u{2009}2", "\(output.sidecar.render)")
        }
    }
}
