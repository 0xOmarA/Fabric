import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The revision 3 shell (DESIGN.md 3.3, C30, C31, C35) rendered over the design corpus through `DesignScene`: the
/// window with nothing selected, with design-review shown at set B's window sizes, with the right card open, with the
/// list pane collapsed and in Increase Contrast, each in light and dark, with the shell's audits and critic packet (right
/// to left is `ShellRightToLeftRenders`', in a process of its own).
/// Each render draws the field, the rail, the list pane and the conversation card; a shown conversation draws its
/// header.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRenders {
    /// The corpus parts the shell's renders seed: design-review with its files, a direct conversation, the spaces of
    /// row 8 for the rail's space tiles, and the announcements room.
    nonisolated static let parts: [CorpusPart] = [.designReview(.files), .row(.aliceDirect), .row(.spaces), .row(.announcements)]

    /// Nothing selected at 1440 x 900 and 760 x 480, light and dark: the card holds "No Conversation Selected" and no
    /// header; the rail and the list pane show.
    @Test func shellRendersWithNothingSelected() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            _ = try await DesignCorpus(scene: scene, session: session).seed(parts: Self.parts)
            var outputs: [RenderOutput] = []
            for size in [DesignSize.standard, .small] {
                for appearance in RenderSet.a.appearances {
                    try await Self.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-no-selection", appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s3-shell-no-selection", context: .other, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.count == 4)
        for output in run.value {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(Self.regions(of: output.sidecar).isSuperset(of: [.field, .rail, .listPane, .card]), "\(output.sidecar.render)")
            #expect(!Self.regions(of: output.sidecar).contains(.conversationHeader) || Self.headerHidden(in: output.sidecar))
        }
    }

    /// design-review shown at every set B window size, light and dark, then with the right card opened on the room's
    /// threads at 1440 x 900 and at 1099 x 800 (opened at that size, so it collapses the list pane), with the list pane
    /// collapsed, and in Increase Contrast; every render draws the shell's regions and the conversation header, and the
    /// critic packet lists them.
    @Test func shellRendersTheConversationAcrossTheMatrix() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell")
        let references = ReferenceLibrary.open(ReferenceLibrary.defaultRoot(repository: DesignRepository.root, environment: ProcessInfo.processInfo.environment))

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: Self.parts)
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            var outputs: [RenderOutput] = []
            for size in DesignSize.setB {
                for appearance in RenderSet.b.appearances {
                    try await Self.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-design-review", appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key, set: .b), into: folder))
                }
            }
            for appearance in RenderSet.c.appearances {
                try await Self.appear(appearance, contrast: .high, in: scene)
                let key = try RenderKey(surface: "s3", state: "shell-design-review", appearance: appearance, contrast: .high)
                outputs.append(try await scene.render(RenderRequest(key: key, set: .c), into: folder))
            }
            let window = try #require(scene.composition.window)
            for size in [DesignSize.standard, DesignSize(width: 1099, height: 800)] {
                await scene.operate("scene.openRightCard") {
                    window.split.showRightCard(false)
                    if let frame = window.window?.frame {
                        window.window?.setFrame(NSRect(origin: frame.origin, size: NSSize(width: size.width, height: size.height)), display: false)
                    }
                    window.window?.layoutIfNeeded()
                    window.perform(.threads)
                }
                for appearance in RenderSet.a.appearances {
                    try await Self.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-right-card", appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            await scene.operate("scene.closeRightCard") {
                window.split.showRightCard(false)
                window.split.toggleListPane()
            }
            for appearance in RenderSet.a.appearances {
                try await Self.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s3", state: "shell-list-collapsed", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let findings = try DesignAudits.write(outputs, surface: "s3-shell", context: .other, into: folder)
            let packet = try CriticPacketBuilder.build(
                CriticPacketRequest(
                    surface: "s3", subjects: ["s3", "s7"], specSections: ["DESIGN.md 3.3", "DESIGN.md C30", "DESIGN.md C31", "DESIGN.md C35"], run: folder,
                    references: references, repository: DesignRepository.root, findings: findings))
            return ShellRun(outputs: outputs, packet: packet)
        }

        // Assert
        let outputs = run.value.outputs
        #expect(outputs.count == DesignSize.setB.count * 2 + 2 + 4 + 2)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(Self.regions(of: output.sidecar).isSuperset(of: [.field, .rail, .listPane, .card, .conversationHeader]), "\(output.sidecar.render)")
        }
        #expect(Set(run.value.packet.renders.map(\.png.lastPathComponent)).isSuperset(of: outputs.map(\.png.lastPathComponent)))
    }

    /// Gives the window `appearance` at `contrast` inside a scene operation before a render, so what follows the
    /// window's appearance (the transcript's restyle and its rows' preparation) is done when the render waits for the
    /// window to be renderable; the renderer then sets the same appearance and nothing changes.
    static func appear(_ appearance: FabricTestHarness.DesignAppearance, contrast: DesignContrast = .standard, in scene: DesignScene) async throws {
        let window = try #require(scene.window)
        let name = RenderAppearance.name(for: appearance, contrast: contrast)
        await scene.operate("scene.appearance") {
            window.appearance = NSAppearance(named: name)
        }
    }

    /// The design regions a render's views name.
    static func regions(of sidecar: RenderSidecar) -> Set<DesignRegion> {
        Set(sidecar.views.compactMap(\.region))
    }

    /// Whether the header's views are hidden in a render.
    static func headerHidden(in sidecar: RenderSidecar) -> Bool {
        sidecar.views.filter { $0.region == .conversationHeader }.allSatisfy { $0.visibility != .shown }
    }
}

/// What the conversation's run produced.
struct ShellRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The shell's critic packet.
    let packet: CriticPacket
}
