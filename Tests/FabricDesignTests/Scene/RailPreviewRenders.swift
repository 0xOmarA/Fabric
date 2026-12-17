import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The assembled window's rail with 0, 3 and 14 top-level spaces, light and dark, at 2x (DESIGN.md 3.5, the owner's
/// word of 2026-11-13 on one column): the renders the design text's rail section shows before and after. The spaces are
/// made in the running scene, as people make them, three first (Fabric Design, Fabric Team, Research), then eleven more
/// (Space 1 to 11) so the rail scrolls.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RailPreviewRenders {
    /// The parts: Design Review's conversation, the direct conversations and rooms, no space.
    nonisolated static let parts: [CorpusPart] = [.designReview(.conversation), .row(.aliceDirect), .row(.bobDirect), .row(.glassExperiments)]

    /// The window with Design Review open renders with 0, 3 and 14 spaces in light and dark; each render's rail shows
    /// as many space tiles as the account has, scrolled where they do not fit.
    @Test func railRendersWithNoneThreeAndFourteenSpaces() async throws {
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let designReview = try #require(corpus.manifest.rooms[.designReview])
            let window = try #require(scene.composition.window)
            await scene.show(designReview, in: corpus.session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            var counts: [Int: Int] = [:]
            counts[0] = try await Self.render(spaces: 0, in: scene, window: window)
            let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
            for name in ["Fabric Design", "Fabric Team", "Research"] {
                let space = try await corpus.createRoom(by: .maya, ["name": .string(name), "creation_content": ["type": "m.space"], "invite": noor])
                try await corpus.noorAccepts(space, named: false)
            }
            try await scene.settle("three space tiles") { corpus.session.rail.displayed.count == 3 }
            counts[3] = try await Self.render(spaces: 3, in: scene, window: window)
            for number in 1...11 {
                let space = try await corpus.createRoom(by: .sam, ["name": .string("Space \(number)"), "creation_content": ["type": "m.space"], "invite": noor])
                try await corpus.noorAccepts(space, named: false)
            }
            try await scene.settle("fourteen space tiles") { corpus.session.rail.displayed.count == 14 }
            counts[14] = try await Self.render(spaces: 14, in: scene, window: window)
            return counts
        }

        #expect(run.value == [0: 0, 3: 3, 14: 14])
    }

    static func render(spaces: Int, in scene: DesignScene, window: MainWindowController)
        async throws -> Int
    {
        for appearance in SnapshotAppearance.allCases {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "s3", state: "rail-\(spaces)-spaces", appearance: appearance)
            _ = try await scene.render(RenderRequest(key: key))
        }
        return window.session?.rail.displayed.count ?? 0
    }
}
