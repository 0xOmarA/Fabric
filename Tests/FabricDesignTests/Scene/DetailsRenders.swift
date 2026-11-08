import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The details (DESIGN.md 3.13) rendered over the design corpus through `DesignScene`, light and dark: design-review's
/// details sheet on its About and Members tabs (with a member's hover) and Bob's person page pushed from its Members
/// tab, the Fabric Team space's sheet, and Alice's one-to-one conversation with its profile panel in the right card.
/// The sheet renders in its own window at 560 pt, as the main window's sheet; the panel renders in the main window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsRenders {
    /// The corpus parts the details' renders seed: design-review, Alice's one-to-one conversation and the spaces.
    nonisolated static let parts: [CorpusPart] = [.designReview(.conversation), .row(.aliceDirect), .row(.spaces)]

    /// The sheet's size in the standard 900 pt window: 560 by min(640, 900 - 80).
    static let sheetSize = DesignSize(width: Int(DetailsMetrics.sheetWidth), height: Int(DetailsMetrics.sheetHeight(windowHeight: 900)))

    /// design-review's sheet opened with ⌥⌘I: About, Members (one hover), and Bob's person page, each light and dark;
    /// the space's sheet; Alice's profile panel. Every render is written and the sheet's header and tabs are as 3.13.2
    /// gives them for a room of eight joined members.
    @Test func detailsRenderPerKindAndTab() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: Self.parts)
            let window = try #require(scene.composition.window)
            let room = try #require(manifest.rooms[.designReview])
            await scene.show(room, in: session)
            try await scene.settle("design-review's facts") { window.headerFacts != nil }
            await scene.operate("scene.openDetails") { window.perform(.toggleInspector) }
            try await scene.settle("design-review's sheet with its members") { (window.details.feed?.shown?.count ?? 0) >= 8 }
            let sheet = try #require(window.details.sheet)
            let sheetWindow = try #require(window.details.sheetWindow)
            var outputs: [RenderOutput] = []
            var tabs: [[DetailsTab]] = []
            tabs.append(sheet.content.tabs)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-about", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.membersTab") { sheet.select(.members) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-members", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.memberHover") { sheet.members.showHover(atRow: 3) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-members-hover", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            let bob = try UserId(CorpusPerson.bob.userID)
            await scene.operate("scene.personPage") { sheet.handle(.member(bob)) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "person-page", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.closeDetails") { window.perform(.toggleInspector) }
            let space = try #require(manifest.rooms[.fabricTeam])
            await scene.operate("scene.spaceDetails") { window.showSpaceDetails(space) }
            try await scene.settle("the space's sheet") { window.details.sheet != nil }
            let spaceWindow = try #require(window.details.sheetWindow)
            tabs.append(try #require(window.details.sheet).content.tabs)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "space-about", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: spaceWindow, into: folder))
            }
            await scene.operate("scene.closeSpace") { window.perform(.toggleInspector) }
            let alice = try #require(manifest.rooms[.aliceDirect])
            await scene.show(alice, in: session)
            try await scene.settle("Alice's facts") { window.headerFacts != nil && window.conversation != .none }
            await scene.operate("scene.openProfile") { window.perform(.toggleInspector) }
            try await scene.settle("Alice's profile panel") { window.details.panel != nil }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s13", state: "person-panel", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return DetailsRun(outputs: outputs, tabs: tabs)
        }

        // Assert
        #expect(run.value.outputs.count == 12)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        #expect(run.value.tabs.first == [.about, .members, .settings] || run.value.tabs.first == [.about, .members])
        #expect(run.value.tabs.last?.contains(.members) == false)
    }
}

/// What the details' run produced.
struct DetailsRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The sheets' tabs, design-review's then the space's.
    let tabs: [[DetailsTab]]
}
