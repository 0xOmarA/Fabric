import AppKit
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The self-test renders of what today's window draws of the corpus rows whose state needs a scene of its own (DESIGN.md
/// 5.2, PLAN W14.17b): row 19's "This Mac isn't verified" in Settings › Privacy & Security, over Noor's identity
/// published by her first device before Fabric signs in; row 19's notifications line in the list pane's footer, over the
/// denied presenter; row 20's list and rail at scale, in a clone of the large account's template; and row 21's sign-in
/// states, each variant's form as the window draws it just before the step that leaves it. Each renders in light and dark with its audits' findings written beside it, and reads its picture: the
/// state's words among the text the render draws, with ink in their frame, or, for single sign-on, the providers'
/// pictures among its pixels.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CorpusSceneRenders {
    /// The fewest pixels (at scale 2) of a provider's picture colour a render holds once it draws the picture: a 20 pt
    /// picture is 1,600.
    static let pictureInk = 400

    /// Row 19's "This Mac isn't verified": Noor's first device published her cross-signing identity before Fabric signed
    /// in, so Fabric's device is not verified by it, and Settings › Privacy & Security says so in its encryption card,
    /// light and dark: the sentence is drawn with ink in its frame.
    @Test
    func rowNineteenRendersThisMacIsNotVerified() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")

        // Act
        let run = try await DesignScene.run { scene in
            try await DesignCorpus.publishNoorsIdentity(in: scene)
            let session = try await scene.signIn()
            _ = try await DesignCorpus(scene: scene, session: session).seedUnverifiedMac()
            await SettingsRenders.answerAccountReads(of: session, in: scene)
            let window = try await SettingsRenders.open(.privacyAndSecurity, in: scene)
            let model = try #require(scene.composition.window?.settings?.model)
            try await scene.settle("the Privacy & Security dot") { model.badges.macUnverified }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "row-19-mac-not-verified", appearance: appearance, size: SettingsRenders.size)
                outputs.append(try await scene.render(RenderRequest(key: key), of: window, into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s24-row-19-mac-not-verified", context: .other, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in run.value {
            let problems = Self.drawn([SecurityRowCopy.thisMacUnverified], in: output)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// Row 19's notifications line: a scene whose presenter reports the permission denied selects the notifications tier,
    /// and the main window draws it as the list pane's footer line, light and dark: "Notifications are off for Fabric"
    /// and its Turn On… button are drawn with ink in their frames.
    @Test
    func rowNineteenRendersTheNotificationsLine() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")
        let expected = BannerSelection.banner(.delivery(.notificationsNotAuthorized(.denied)))

        // Act
        let run = try await DesignScene.run(presenter: .denied) { scene in
            let session = try await scene.signIn()
            try await scene.settle("the notifications tier") { session.health.selection == expected }
            let line = HealthLine.of(.delivery(.notificationsNotAuthorized(.denied)), wording: HealthWording(user: session.surface.account.userId))
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "row-19-notifications-line", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s3-row-19-notifications-line", context: .other, into: folder)
            return (outputs, [line.text] + (line.button.map { [$0.title] } ?? []))
        }

        // Assert
        let (outputs, words) = run.value
        #expect(words.count == 2, "\(words)")
        #expect(outputs.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in outputs {
            let problems = Self.drawn(words, in: output)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// The fewest list rows and rail space tiles a render of row 20's account shows: a 900 pt window shows dozens of
    /// rooms and more than a dozen of the 200 spaces.
    static let atScale = 10

    /// Row 20's list and rail at scale (set H) in a clone of the large account's template, light and dark: the list
    /// pane shows rows of the account's 3,000 rooms ("Room 0001" onwards) and the rail shows tiles of its 200 spaces
    /// inside the window, each tile with ink in its frame.
    @Test
    func rowTwentyRendersTheListAndRailAtScale() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")
        let template = try await DesignCorpusTemplate.template(.largeAccount)

        // Act
        let run = try await DesignScene.run(cloning: template) { scene, _ in
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s4", state: "row-20-large-account", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s4-row-20-large-account", context: .other, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in run.value {
            let rooms = RenderedTranscript.listRows(in: output.sidecar).filter { $0.contains("Room ") }
            #expect(rooms.count >= Self.atScale, "\(output.sidecar.render): \(RenderedTranscript.listRows(in: output.sidecar))")
            /* The rail lays out all 200 tiles; the render draws those inside the window. */
            let height = Double(output.criticPixels.height / output.criticPixels.scale)
            let tiles = output.sidecar.views.filter { view in
                view.visibility == .shown && (view.identifier ?? "").contains(GeometryPart.railSpace.rawValue) && view.frame.y >= 0
                    && view.frame.maxY <= height
            }
            #expect(tiles.count >= Self.atScale, "\(output.sidecar.render): \(tiles.count) space tiles in the window")
            for tile in tiles where InkMeasure.colours(in: tile.frame, of: output.criticPixels) <= 2 {
                Issue.record("\(output.sidecar.render): the space tile at \(tile.frame) is blank")
            }
        }
    }

    /// Row 21: each sign-in variant's own state as the window's sign-in page draws it, in a scene of its own, light and
    /// dark, just before the step that leaves it: the password form under "Sign in to example.org" with its Continue;
    /// OAuth's "Continue with example.org"; single sign-on's GitHub and GitLab buttons with the pictures `example.org`'s
    /// media serves (GitLab's orange among the render's pixels); registration's token stage with its field. Each ends
    /// signed in.
    @Test(arguments: SignInVariant.allCases)
    func rowTwentyOneRendersEachSignInVariant(_ variant: SignInVariant) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")
        let state = "row-21-\(Self.stateName(of: variant))"

        // Act
        let run = try await DesignScene.run { scene in
            var outputs: [RenderOutput] = []
            _ = try await scene.signIn(variant) { _ in
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: "s22", state: state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s22-\(state)", context: .other, into: folder)
            return (outputs, scene.shownSession() != nil)
        }

        // Assert
        let (outputs, signedIn) = run.value
        #expect(signedIn)
        #expect(outputs.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in outputs {
            var problems = Self.drawn(Self.words(of: variant), in: output)
            if variant == .singleSignOn {
                let ink = Self.pixels(near: DesignScene.providerColours[1], in: output.criticPixels)
                if ink < Self.pictureInk {
                    problems.append("GitLab's picture is not drawn: \(ink) pixels of its colour")
                }
            }
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// The words a variant's sign-in state draws.
    static func words(of variant: SignInVariant) -> [String] {
        let server = DesignWorlds.home
        return switch variant {
        case .password: [SetupCopy.signInTo(server), SetupCopy.passwordPlaceholder, SetupCopy.continueButton]
        case .oauth: [SetupCopy.signInTo(server), SetupCopy.continueWith(server)]
        case .singleSignOn: [SetupCopy.signInTo(server)] + DesignScene.providers.map(\.name)
        case .tokenRegistration: [AuthCopy.tokenField]
        }
    }

    /// The render state's name of a variant.
    static func stateName(of variant: SignInVariant) -> String {
        switch variant {
        case .password: "password"
        case .oauth: "oauth"
        case .singleSignOn: "single-sign-on"
        case .tokenRegistration: "token-registration"
        }
    }

    /// What `output` fails to draw of `words`: each must be among the texts its sidecar draws, with ink in its frame.
    static func drawn(_ words: [String], in output: RenderOutput) -> [String] {
        var problems: [String] = []
        for word in words {
            let frames = RenderedText.frames(of: word, in: output.sidecar)
            if frames.isEmpty {
                problems.append("\(word) not drawn in \(RenderedText.texts(in: output.sidecar))")
            }
            for frame in frames where InkMeasure.colours(in: frame, of: output.criticPixels) <= 2 {
                problems.append("\(word) at \(frame) is blank")
            }
        }
        return problems
    }

    /// How many pixels of `pixels` are within 12 of 255 of `colour` in every channel.
    static func pixels(near colour: CorpusColour, in pixels: RenderPixels) -> Int {
        var count = 0
        for y in 0..<pixels.height {
            for x in 0..<pixels.width {
                guard let pixel = pixels.colour(x: x, y: y) else {
                    continue
                }
                let close =
                    abs(pixel.red * 255 - Double(colour.red)) <= 12 && abs(pixel.green * 255 - Double(colour.green)) <= 12
                    && abs(pixel.blue * 255 - Double(colour.blue)) <= 12
                if close {
                    count += 1
                }
            }
        }
        return count
    }
}
