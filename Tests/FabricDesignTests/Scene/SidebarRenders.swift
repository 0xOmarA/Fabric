import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The list pane's Home list (DESIGN.md 3.4, C32 to C34) rendered over the design corpus through `DesignScene`, in
/// light and dark: the sections with design-review selected, the Unread filter on, and Rooms collapsed with Low
/// Priority open. Each render shows the list header and the conversations in Slack's sections.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarRenders {
    /// The corpus parts the list's renders seed: rooms with unread messages and mentions, direct conversations (one
    /// with a refused send), the spaces' rooms, invitations, favourites, a user tag and Low Priority.
    nonisolated static let parts: [CorpusPart] = [
        .designReview(.conversation), .row(.aliceDirect), .row(.bobDirect), .row(.glassExperiments), .row(.community), .row(.spaces), .row(.invites),
        .row(.tags), .row(.announcements),
    ]

    /// The Home list in light and dark: as seeded with design-review shown, with the Unread filter on, and with Rooms
    /// collapsed and Low Priority expanded; every render's list pane shows the header "Home" and its conversation rows,
    /// and the sections follow 3.4.3's order.
    @Test func homeListRendersItsSectionsInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sidebar")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: Self.parts)
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            let list = session.list
            var outputs: [RenderOutput] = []
            var sections: [[SidebarSectionID]] = []
            let states: [(String, @MainActor () -> Void)] = [
                ("home", {}),
                ("home-unread", { list.setFilter(SidebarFilter(unread: true)) }),
                (
                    "home-collapsed",
                    {
                        list.setFilter(SidebarFilter())
                        list.toggle(.rooms)
                        list.toggle(.lowPriority)
                    }
                ),
            ]
            for (state, change) in states {
                await scene.operate("scene.\(state)", change)
                sections.append(list.rows.compactMap { row in if case .header(let header) = row { header.section } else { nil } })
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s4", state: state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s4-home", context: .other, into: folder)
            return SidebarRun(outputs: outputs, sections: sections, header: list.header.title)
        }

        // Assert
        #expect(run.value.outputs.count == 6)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(!RenderedTranscript.listRows(in: output.sidecar).isEmpty, "\(output.sidecar.render)")
        }
        #expect(run.value.header == "Home")
        let home = try #require(run.value.sections.first)
        #expect(home == home.sorted())
        #expect(home.first == .invitations)
        #expect(home.contains(.favourites) && home.contains(.rooms) && home.contains(.directMessages) && home.contains(.lowPriority))
    }
}

/// What the sidebar's run produced.
struct SidebarRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The sections each state listed, top to bottom.
    let sections: [[SidebarSectionID]]
    /// The list header's name.
    let header: String
}
