import AppKit
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// `DesignScene` (DESIGN.md 5.2, 5.4; W14.17): the production app role over the corpus's in-process worlds on one manual
/// clock, signed in through the sign-in form, rendering its own window offscreen. These checks hold for every window
/// wave 14 builds: a scene ends quiescent, renders are sRGB, no window is ever on screen, a render of real data is not
/// blank, the contrast sampler reads ink from a render's pixels, and row 19's notification tier is selected from the
/// presenter's answer alone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DesignSceneTests {
    /// A scene that signed Noor in through the form and synced ends with its app quit, no sleeper on its clock, no
    /// tracked task alive and no file or database connection the app opened still open (lint L24 keeps it from starting
    /// a process at all).
    @Test
    func designSceneEndsQuiescent() async throws {
        // Arrange
        let presenter = DesignScenePresenter.quiet

        // Act
        let run = try await DesignScene.run(presenter: presenter) { scene in
            _ = try await scene.signIn()
            await scene.rest()
        }

        // Assert
        #expect(run.end.launched)
        #expect(run.end.phase == "ended", "\(run.end)")
        #expect(run.end.sleepers.isEmpty, "\(run.end)")
        #expect(run.end.busyTasks == 0 && run.end.liveTasks == 0, "\(run.end)")
        #expect(run.end.openFiles.isEmpty, "\(run.end)")
    }

    /// The main window showing the DM with Alice, which her peer and Noor's own sends made over two days, renders as a
    /// real picture: dozens of colours (a blank or one-colour render has one or two), less than 95 percent of it one flat
    /// fill, the transcript's own area drawn with its messages, and Alice's name among the text drawn.
    @Test
    func renderOfTodaysWindowIsNotBlank() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "todays-window")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed([.aliceDirect])
            let room = try #require(manifest.rooms[.aliceDirect])
            session.show(room, anchor: .liveEnd, thread: .main)
            return try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "alice-direct", appearance: .dark)), into: folder)
        }

        // Assert
        let picture = PixelSummary(run.value.pixels)
        let transcript = try #require(run.value.sidecar.views.first { $0.className == "FabricUI.TimelineTableView" })
        let messages = PixelSummary(run.value.pixels, in: transcript.frame)
        #expect(picture.distinctColours > 64, "\(picture)")
        #expect(picture.shareOfMostCommonColour < 0.95, "\(picture)")
        #expect(messages.distinctColours > 16, "\(messages)")
        #expect(messages.shareOfMostCommonColour < 0.98, "\(messages)")
        let drawn = run.value.sidecar.views.flatMap { view in view.textRuns.map(\.text) + [view.accessibility?.label].compactMap(\.self) }
        #expect(drawn.contains { $0.contains(CorpusPerson.alice.displayName) }, "\(drawn)")
    }

    /// Renders are tagged sRGB and their pixels are sRGB values (a swatch of `systemBlue` reads as AppKit's own sRGB
    /// conversion of it, not as the display's numbers), and from launch to quit no window of the process is on screen
    /// or visible, the production window included.
    @Test
    func rendersAreSRGBAndWindowsNeverShow() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "srgb")
        let watch = ScreenWatch()
        let swatchWindow = FixtureWindows.make()
        let content = try #require(swatchWindow.contentView)
        content.addSubview(FixtureWindows.swatch(frame: content.bounds, colour: .systemBlue))
        let expected = try #require(RenderAuditTests.srgb(.systemBlue, in: .aqua))

        // Act
        let run = try await DesignScene.run { scene in
            watch.look()
            _ = try await scene.signIn()
            watch.look()
            let window = try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: "signed-in", appearance: .light)), into: folder)
            watch.look()
            let swatch = try WindowRenderer.render(swatchWindow, RenderRequest(key: try RenderKey(surface: "fixture", state: "system-blue", appearance: .light)), into: folder)
            watch.look()
            return [window, swatch]
        }
        watch.look()

        // Assert
        #expect(run.value.allSatisfy { PNGPixels.isSRGB($0.png) })
        let centre = try #require(run.value.last?.pixels.colour(x: 1100, y: 720))
        #expect(centre.deltaE(to: expected) < 0.6, "\(centre.hex) against \(expected.hex)")
        #expect(watch.onScreen.isEmpty, "\(watch.onScreen)")
        #expect(watch.visible.isEmpty, "\(watch.visible)")
        #expect(watch.looks >= 5)
    }

    /// The contrast sampler over scene renders: in Alice's DM rendered dark, the render's sidecar with one message's ink
    /// planted black (a view that never set its colour draws in the context's black) flags that message against the
    /// dark card's pixels, while the same plant on the light render, where black is legible, is not flagged.
    @Test
    func contrastSamplerFlagsDarkTextOnTheDarkCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "dark-text")
        let plantedText = CorpusText.aliceConversation.last?.text ?? ""

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed([.aliceDirect])
            let room = try #require(manifest.rooms[.aliceDirect])
            session.show(room, anchor: .liveEnd, thread: .main)
            var outputs: [RenderOutput] = []
            for appearance in [DesignAppearance.dark, .light] {
                outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "dark-text", appearance: appearance)), into: folder))
            }
            return outputs
        }
        let black = try #require(SRGBColour(hex: "#000000"))
        let planted = run.value.map { DarkInk.plant(black, onRunsContaining: plantedText, in: $0.sidecar) }

        // Assert
        let flagged = zip(planted, run.value).map { plant, output in
            ContrastSampler.findings(in: plant.sidecar, pixels: output.pixels).compactMap { finding -> String? in
                if case .lowContrast(let text, _, _, _, _) = finding.problem { text } else { nil }
            }
        }
        #expect(planted.allSatisfy { $0.changed >= 1 })
        #expect(flagged[0].contains { $0.contains(plantedText) }, "\(flagged[0])")
        #expect(!flagged[1].contains { $0.contains(plantedText) }, "\(flagged[1])")
    }

    /// Corpus row 19's "notifications not authorized": a scene composed with a denied presenter selects the
    /// notifications tier, read by the app's own authorization monitor into the health board and chosen by the window.
    @Test
    func deniedPresenterSelectsTheNotificationsLine() async throws {
        // Arrange
        let expected = BannerSelection.banner(.delivery(.notificationsNotAuthorized(.denied)))

        // Act
        let run = try await DesignScene.run(presenter: .denied) { scene in
            let session = try await scene.signIn()
            try await scene.settle("the notifications tier") { session.health.selection == expected }
            return session.health.selection
        }

        // Assert
        #expect(run.value == expected)
    }

    /// The healthy scene (quiet presenter, nothing failing) selects no health tier once it is renderable, so the check
    /// above tells the composed state apart from the scene's normal one.
    @Test
    func healthySceneShowsNoHealthLineOrBanner() async throws {
        // Arrange
        let presenter = DesignScenePresenter.quiet

        // Act
        let run = try await DesignScene.run(presenter: presenter) { scene in
            let session = try await scene.signIn()
            try await scene.waitForRenderable()
            return session.health.selection
        }

        // Assert
        #expect(run.value == .none, "\(run.value)")
    }
}

/// Plants the dark-text mistake in a render's sidecar: every text run containing a message declares black ink, as a
/// message view that never set its colour draws it in the context's black.
enum DarkInk {
    /// `sidecar` with every run containing `text` declaring `ink`; how many runs it changed.
    static func plant(_ ink: SRGBColour, onRunsContaining text: String, in sidecar: RenderSidecar) -> (sidecar: RenderSidecar, changed: Int) {
        var changed = 0
        let views = sidecar.views.map { view in
            SidecarView(
                id: view.id, parent: view.parent, className: view.className, origin: view.origin, identifier: view.identifier, region: view.region,
                frame: view.frame, visibility: view.visibility, alpha: view.alpha, glass: view.glass, colours: view.colours,
                textRuns: view.textRuns.map { run in
                    guard run.text.contains(text) else {
                        return run
                    }
                    changed += 1
                    return SidecarTextRun(
                        text: run.text, font: run.font, size: run.size, weight: run.weight, ink: .declared(ink), colourRole: run.colourRole,
                        frame: run.frame)
                }, symbols: view.symbols, accessibility: view.accessibility, nextKeyView: view.nextKeyView, control: view.control, bubble: view.bubble)
        }
        let planted = RenderSidecar(
            render: sidecar.render, set: sidecar.set, scale: sidecar.scale, displayOptions: sidecar.displayOptions,
            transcriptTextSize: sidecar.transcriptTextSize, media: sidecar.media, views: views, menus: sidecar.menus,
            initialKeyView: sidecar.initialKeyView)
        return (planted, changed)
    }
}
