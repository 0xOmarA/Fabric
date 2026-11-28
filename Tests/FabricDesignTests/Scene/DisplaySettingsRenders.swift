import AppKit
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// C-346: the assembled window under each of macOS's other display settings, so a review sees it readable under every
/// one and not only at the standard options and Increase Contrast: Design Review shown at 1440 x 900 with Reduce
/// Transparency, Reduce Motion and Differentiate Without Colour each on alone, in light and dark, every render's sidecar
/// carrying the one flag it was given (the review list's screen "The main window under each display setting").
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DisplaySettingsRenders {
    /// Each display setting the scenes had no picture of, with the one flag it turns on.
    nonisolated static let settings: [(name: String, options: DesignDisplayOptions)] = [
        ("reduce-transparency", DesignDisplayOptions(reduceTransparency: .on, increaseContrast: .off, reduceMotion: .off, differentiateWithoutColour: .off)),
        ("reduce-motion", DesignDisplayOptions(reduceTransparency: .off, increaseContrast: .off, reduceMotion: .on, differentiateWithoutColour: .off)),
        ("differentiate-without-colour", DesignDisplayOptions(reduceTransparency: .off, increaseContrast: .off, reduceMotion: .off, differentiateWithoutColour: .on)),
    ]

    /// Six renders, each setting in light and dark, each with the shell's regions drawn and its own flag on alone.
    @Test func theWindowRendersUnderEachDisplaySetting() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "display-settings")

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, corpus in
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: corpus.session)
            var outputs: [(name: String, output: RenderOutput)] = []
            for setting in Self.settings {
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-\(setting.name)", appearance: appearance)
                    outputs.append((setting.name, try await scene.render(RenderRequest(key: key, displayOptions: setting.options), into: folder)))
                }
            }
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == Self.settings.count * RenderSet.a.appearances.count)
        for (name, output) in outputs {
            let wanted = try #require(Self.settings.first { $0.name == name }).options
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(output.sidecar.displayOptions == wanted, "\(output.sidecar.render): \(output.sidecar.displayOptions)")
            #expect(ShellRenders.regions(of: output.sidecar).isSuperset(of: [.field, .rail, .listPane, .card, .conversationHeader]), "\(output.sidecar.render)")
        }
    }
}
