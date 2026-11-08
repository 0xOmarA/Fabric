import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The list pane's Home list (DESIGN.md 3.4, 3.5, C32 to C34) rendered over the design corpus through `DesignScene`,
/// in light and dark: the sections with design-review selected, the Unread filter on, Rooms collapsed with Low
/// Priority open, the small window with the "Unread mentions" capsule, standard rows, and a space's scope. Each
/// render shows the list header and the conversations in Slack's sections.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarRenders {
    /// The corpus parts the list's renders seed: rooms with unread messages and mentions, direct conversations (one
    /// with a refused send), the spaces' rooms, invitations, favourites, a user tag and Low Priority.
    nonisolated static let parts: [CorpusPart] = [
        .designReview(.conversation), .row(.aliceDirect), .row(.bobDirect), .row(.glassExperiments), .row(.community), .row(.spaces), .row(.invites),
        .row(.tags), .row(.announcements),
    ]

    /// The Home list in light and dark: as seeded with design-review shown, with the Unread filter on, with Rooms
    /// collapsed and Low Priority expanded, at 760 x 480 where Trail Planning's mention is below the visible rows (the
    /// capsule shows), with standard rows, and in the Fabric Design space's scope (its name in the header); every
    /// render's list pane shows its conversation rows, and the sections follow 3.4.3's order.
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
            let space = try #require(manifest.rooms[.fabricDesign])
            let states: [(String, DesignSize, @MainActor () -> Void)] = [
                ("home", .standard, {}),
                ("home-unread", .standard, { list.setFilter(SidebarFilter(unread: true)) }),
                (
                    "home-collapsed", .standard,
                    {
                        list.setFilter(SidebarFilter())
                        list.toggle(.rooms)
                        list.toggle(.lowPriority)
                    }
                ),
                (
                    "home-small", .small,
                    {
                        list.toggle(.rooms)
                        list.toggle(.lowPriority)
                    }
                ),
                ("home-standard", .standard, { list.setDensity(.standard) }),
                (
                    "space", .standard,
                    {
                        list.setDensity(.compact)
                        session.listModel.setFilter(.space(space))
                    }
                ),
            ]
            var capsule: [String: Bool] = [:]
            for (state, size, change) in states {
                await scene.operate("scene.\(state)", change)
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s4", state: state, appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
                sections.append(list.rows.compactMap { row in if case .header(let header) = row { header.section } else { nil } })
                capsule[state] = !list.mentionsCapsule.isHidden
            }
            _ = try DesignAudits.write(outputs, surface: "s4-home", context: .other, into: folder)
            return SidebarRun(outputs: outputs, sections: sections, headers: [list.header.title], capsule: capsule)
        }

        // Assert
        #expect(run.value.outputs.count == 12)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(!RenderedTranscript.listRows(in: output.sidecar).isEmpty, "\(output.sidecar.render)")
        }
        #expect(run.value.headers == ["Fabric Design"])
        #expect(run.value.capsule["home-small"] == true)
        #expect(run.value.capsule["home"] == false)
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
    /// The list header's name at the end.
    let headers: [String]
    /// Whether the "Unread mentions" capsule showed after each state's renders.
    let capsule: [String: Bool]
}
