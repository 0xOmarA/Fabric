import AppKit
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricStrings
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The self-test renders of what today's window draws of the corpus rows whose state needs a scene of its own (DESIGN.md
/// 5.2, PLAN W14.17b): row 17's gap row after the transport failure, its history held; row 19's "This Mac isn't verified"
/// in Settings › Privacy & Security, over Noor's identity published by her first device before Fabric signed in; row 19's
/// notifications line in the list pane's footer, over the denied presenter; row 19's catch-up, the list reading catching
/// up; row 20's list and rail at scale and its skeleton segments, in clones of the large account's template; and row
/// 21's sign-in states, each variant's form as the window draws it just before the step that leaves it. Each renders in
/// light and dark with its audits' findings written beside it, and reads its picture: the state's words among the text
/// the render draws (text runs and other drawn text, never an accessibility label), with ink in their frame, or, for
/// single sign-on, the providers' pictures among its pixels. Every scene but row 21's, whose subject is the sign-in a
/// clone skips, is a clone of a template (`DesignCorpusTemplate`); the large account's and the catch-up's are built
/// before the suite's tests.
@MainActor
@Suite(.serialized, .scratchDirectory, .designTemplates([.largeAccount, .catchUp]))
struct CorpusSceneRenders {
    /// The fewest pixels (at scale 2) of a provider's picture colour a render holds once it draws the picture: a 20 pt
    /// picture is 1,600.
    static let pictureInk = 400

    /// Row 17's gap row after the transport failure: once Fabric's transport is let through again, its limited sync
    /// leaves a gap in Launch Notes before the messages it carried, and while the world holds the room's history the
    /// window, showing the room scrolled up to where those messages start, draws the gap row above them, loading what is
    /// missing ("Loading messages…"), light and dark, with ink in its frame.
    @Test
    func rowSeventeenRendersTheGapRowAfterTheTransportFailure() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")

        // Act
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: [.row(.delays)], entering: false)) { scene, corpus in
            var outputs: [RenderOutput] = []
            let entry = try await corpus.enterTransportFailure { room in
                /* The limited sync's messages fill the window from its live end; the user scrolls up to where they
                   start, as the transcript's top row is the gap's. */
                await scene.show(room, in: corpus.session)
                let table = try #require(scene.composition.window?.timeline.table)
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    try await scene.waitForRenderable()
                    await scene.operate("scene.scrollToTheGap") { table.scrollRowToVisible(0) }
                    let key = try RenderKey(surface: "s8", state: "row-17-gap-row", appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            try await entry.withdraw()
            _ = try DesignAudits.write(outputs, surface: "s8-row-17-gap-row", context: .other, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in run.value {
            let problems = Self.drawn([L10n.timelineGapLoading()], in: output)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// Row 19's "This Mac isn't verified": Noor's first device published her cross-signing identity before Fabric signed
    /// in, so Fabric's device is not verified by it, and Settings › Privacy & Security says so in its encryption card,
    /// light and dark: the card's sentence (`PrivacyCopy.macUnverified`, the line the pane draws when another device can
    /// verify this Mac) is drawn with ink in its frame.
    @Test
    func rowNineteenRendersThisMacIsNotVerified() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")

        // Act
        let run = try await DesignScene.run(cloning: .unverifiedMac) { scene, corpus in
            await SettingsRenders.answerAccountReads(of: corpus.session, in: scene)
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
            let problems = Self.drawn([PrivacyCopy.macUnverified], in: output)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// Row 19's notifications fact: a scene whose presenter reports the permission denied selects the notifications tier
    /// once the fact has held `DeliveryNoticeHold.settle`, the clock moved by it only once the session's own read of the
    /// board has landed (`lastRead`, when the hold starts; the read can land after the scene first rests), and the main window draws it as Slack's permission banner along its foot (`states/038`), light and dark: "Notifications
    /// are off for Fabric." and its "Turn on notifications" link are drawn with ink in their frames. Each render is written
    /// beside Slack's banner: its permission banner in light (`states/038`), its foot banner in dark (`dark-extra/004`).
    @Test
    func rowNineteenRendersTheNotificationsLine() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")
        let expected = BannerSelection.banner(.delivery(.notificationsNotAuthorized(.denied)))

        // Act
        let run = try await DesignScene.run(cloning: .signedIn, presenter: .denied) { scene, corpus in
            let session = corpus.session
            let board = try #require(scene.composition.process?.environment.board)
            let key = session.surface.key
            try await scene.settle("the denied permission on the board", untilAsync: {
                await board.health(of: key) == .degraded(.notificationsNotAuthorized(.denied))
            })
            try await scene.settle("the session's read of the denied permission, which starts its hold") {
                session.health.lastRead == .degraded(.notificationsNotAuthorized(.denied))
            }
            await scene.advanceFromRest(by: DeliveryNoticeHold.settle)
            try await scene.settle("the notifications tier") { session.health.selection == expected }
            let banner = try #require(NotificationsBannerContent.of(.notificationsNotAuthorized(.denied)))
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "row-19-notifications-line", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s3-row-19-notifications-line", context: .other, into: folder)
            for output in outputs {
                let light = output.sidecar.render.appearance == .light
                _ = try CallReplica.sideBySide(
                    output, reference: light ? "states/038-permission-banner-notifications-window-bottom-light.jpg" : "dark-extra/004-window-new-line-thread-replies-banner-dark.png")
            }
            return (outputs, [banner.sentence, banner.link])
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

    /// Row 19's catch-up as the window draws it: a clone of the catch-up template, whose Mac was closed while Release Bot
    /// posted 3,204 messages into Status Feed, launches with its syncs held, and its list reads catching up from the
    /// freshness board; once the board's catch-up has held `DeliveryNoticeHold.settle`, the list pane's foot draws one waiting footer line [C36] with ink in its frame, its sentence
    /// whole (wrapped, never cut) and no status line of the pane's own beside it (`SidebarLook.catchUpProblems`), light
    /// and dark. Then the held sync brings the catch-up and the list reads live.
    @Test
    func rowNineteenRendersTheCatchUp() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")

        // Act
        let run = try await DesignScene.run(cloning: .catchUp, launch: .shown) { scene, corpus in
            let list = corpus.session.listModel
            scene.renderedFreshness = .catchingUp
            let board = try #require(scene.composition.process?.environment.board)
            let key = corpus.session.surface.key
            try await scene.settle("the catch-up on the board", untilAsync: { await board.catchUp(of: key) != nil })
            await scene.advanceFromRest(by: DeliveryNoticeHold.settle)
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s4", state: "row-19-catch-up", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s4-row-19-catch-up", context: .other, into: folder)
            scene.renderedFreshness = .live
            try corpus.releaseCatchUp()
            try await scene.settle("the list live after the catch-up") { list.freshness == .live }
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in run.value {
            let line = SidebarLook.footerLines(in: output.sidecar).first?.text ?? HealthLine.catchingUp(.serverPreparing).text
            let problems = Self.drawn([line], in: output) + SidebarLook.catchUpProblems(in: output.sidecar)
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
            let problems = Self.atScale(in: output)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// Row 20's skeleton segments: a clone of the large account's data root as it stood when the first sync had committed
    /// the skeleton's head and `DesignCorpus.skeletonImageSegment` segments of rooms, launched with its syncs held, so the
    /// store is still being created: the list shows rooms of the committed segments, most active first, above the
    /// footer's "Loading rooms…" line [C36], with ink in its frame, light and dark. The list runs on past the pane and
    /// ends at the footer's top line, so no room's name is drawn under a line (`SidebarLook.footerCoverProblems`).
    @Test
    func rowTwentyRendersTheSkeletonSegments() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-scenes")
        let template = try await DesignCorpusTemplate.template(.largeAccount)
        let image = try #require(template.skeletonImage)

        // Act
        let run = try await DesignScene.run(cloning: template, root: image, launch: .shown, beforeLaunch: { scene in
            let world = scene.worlds.org
            for device in world.routes.loggedInDevices(of: try UserId(CorpusPerson.noor.userID)) {
                world.model.holdSyncs(of: device)
            }
        }) { scene, _ in
            scene.renderedFreshness = .neverLoaded
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s4", state: "row-20-skeleton-segments", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s4-row-20-skeleton-segments", context: .other, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in run.value {
            let rooms = RenderedTranscript.listRows(in: output.sidecar).filter { $0.contains("Room ") }
            var problems = Self.drawn([L10n.roomListLoading()], in: output) + SidebarLook.footerCoverProblems(in: output.sidecar)
            if rooms.count < Self.atScale {
                problems.append("\(rooms.count) room rows in \(RenderedTranscript.listRows(in: output.sidecar))")
            }
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// What a render of row 20's account fails to draw at scale: `atScale` list rows of its rooms, and `atScale` rail
    /// space tiles whole inside the rail's space region, each with ink in its frame. The rail lays out every tile; the
    /// region shows those inside its visible part, and the tiles below it (cut at its foot, or beyond) are scrolled to.
    static func atScale(in output: RenderOutput) -> [String] {
        var problems: [String] = []
        let rooms = RenderedTranscript.listRows(in: output.sidecar).filter { $0.contains("Room ") }
        if rooms.count < atScale {
            problems.append("\(rooms.count) room rows in \(RenderedTranscript.listRows(in: output.sidecar))")
        }
        guard let region = output.sidecar.views.first(where: { $0.visibility == .shown && $0.identifier == ShellIdentifier.spaceRegion.rawValue })?.frame
        else {
            problems.append("no space region is shown")
            return problems
        }
        let tiles = output.sidecar.views.filter { view in
            view.visibility == .shown && (view.identifier ?? "").contains(GeometryPart.railSpace.rawValue) && view.frame.y >= region.y
                && view.frame.y + view.frame.height <= region.y + region.height
        }
        if tiles.count < atScale {
            problems.append("\(tiles.count) space tiles whole in the space region \(region)")
        }
        for tile in tiles where InkMeasure.colours(in: tile.frame, of: output.criticPixels) <= 2 {
            problems.append("the space tile at \(tile.frame) is blank")
        }
        return problems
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
