import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// `DesignScene` (DESIGN.md 5.2, 5.4; W14.17): the production app role over the corpus's in-process worlds on one manual
/// clock, a clone of the template Noor signed in to through the sign-in form, rendering its own window offscreen. These checks hold for every window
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
        let run = try await DesignScene.run(cloning: .signedIn, presenter: presenter) { scene, _ in
            await scene.rest()
        }

        // Assert
        #expect(run.end.launched)
        #expect(run.end.phase == "ended", "\(run.end)")
        #expect(run.end.sleepers.isEmpty, "\(run.end)")
        #expect(run.end.busyTasks == 0 && run.end.liveTasks == 0, "\(run.end)")
        #expect(run.end.openFiles.isEmpty, "\(run.end)")
    }

    /// A scene whose body leaves a tracked task alive (parked at a wait nothing ends) fails at its end: `DesignScene.run`
    /// checks every scene's end as `designSceneEndsQuiescent` does and throws, naming the task left alive, even though
    /// the body returned. Without that check the scene's run returns and every other design scene could leave a task
    /// alive unseen (the timeline's controller cycle of CR-W14-63 (12)).
    @Test
    func aSceneThatLeavesATrackedTaskAliveFailsAtItsEnd() async throws {
        // Arrange
        let release = WakeSignal()
        let left = LeftTask()

        // Act
        let failure = await #expect(throws: DesignSceneFailure.self) {
            _ = try await DesignScene.run(cloning: .signedIn) { scene, _ in
                let generation = release.generation
                left.task = scene.time.activity.root("test.leftAlive") { await release.wait(since: generation) }
                await scene.rest()
            }
        }
        release.notify()
        await left.task?.value

        // Assert
        guard case .notQuiescentAtEnd(let problems, _) = failure else {
            Issue.record("the scene ended without failing: \(String(describing: failure))")
            return
        }
        #expect(problems == ["0 tracked tasks busy, 1 alive"], "\(problems)")
    }

    /// The account's store fails its first two opens with an I/O error (the first write of the inbox's journal, the
    /// runtime's own first file), as a loaded Mac's store answered (UNSTABLE.txt 11-27 19:19, 1128-234218-b566:
    /// `.rested("Noor's device keys on example.org")`): the account's runtime cannot start, and its ownership tries
    /// again at its own deadlines (2 s, then 4 s later), beyond the rest patience. The sign-in's settles move the clock
    /// to those starts instead of resting short of them, and the scene comes to rest with Noor's account owned and no
    /// storage problem. Fails if a settle rests at a start still due, or if the faults never reached the store.
    @Test
    func aStoreThatFailsItsFirstOpenOpensAtTheAccountsNextStart() async throws {
        // Arrange
        let inbox = "inbox.sqlite-journal"

        // Act
        let run = try await DesignScene.run(storage: .faultable) { scene in
            let storage = try #require(scene.storage)
            storage.failNextWrites(2, toFileNamed: inbox)
            let session = try await scene.signIn()
            let key = session.surface.key
            let process = try #require(scene.composition.process)
            let owned: Bool = if case .owning = await process.runtime.coordinator.state(of: key) { true } else { false }
            let problem = await process.environment.board.accountProblem(of: key)
            let failed = storage.ledger.events.filter { $0.file.hasSuffix(inbox) && $0.outcome != .performed }.count
            return (owned, problem, scene.moves.map(\.reason), failed)
        }

        // Assert
        let (owned, problem, moves, failed) = run.value
        #expect(failed == 2, "the inbox journal's writes that failed: \(failed)")
        #expect(owned)
        #expect(problem == nil, "\(String(describing: problem))")
        #expect(moves.contains { $0.contains("store did not open; its start is due again") }, "\(moves)")
    }

    /// A request FabricNet started that a gate no activity tracks holds back from the worlds makes the scene's rest end
    /// with one exchange more on the wire than the worlds hold, without moving the clock (the rest rule, BB 3.7,
    /// CR-W13-168): Noor's next long poll, asked for once the worlds answer the parked one, is held at the gate. Once
    /// the gate lets it through, the world parks it and the scene rests.
    @Test
    func aRequestHeldBetweenFabricNetAndTheWorldsFailsTheScenesRest() async throws {
        // Arrange
        let gate = DesignHandOffGate()

        // Act
        let run = try await DesignScene.run(cloning: .signedIn, handOff: { gate.transport(over: $0) }) { scene, _ in
            await scene.rest()
            gate.close(holding: "/_matrix/client/v3/sync")
            let answered = scene.answerParkedLongPollsNow()
            let before = scene.time.continuous.now.offset
            let held = await scene.restEnd()
            let heldByWorlds = scene.wire.heldByWorlds
            let atTheEnd = scene.time.continuous.now.offset
            let atTheGate = gate.heldCount
            let released = gate.open()
            let after = await scene.restEnd()
            return LateHandOff(
                answered: answered, held: held, heldByWorlds: heldByWorlds, clockMoved: atTheEnd - before, atTheGate: atTheGate, released: released,
                after: after)
        }

        // Assert
        #expect(run.value.answered == 1, "\(run.value)")
        #expect(run.value.held == .exchangesUnmatched(DesignExchanges(onTheWire: run.value.heldByWorlds + 1, heldByWorlds: run.value.heldByWorlds)), "\(run.value)")
        #expect(run.value.clockMoved == .zero, "\(run.value)")
        #expect(run.value.atTheGate == 1, "\(run.value)")
        #expect(run.value.released == 1, "\(run.value)")
        #expect(run.value.after == .rested, "\(run.value)")
    }

    /// A sign-in the corpus adds over the scene's process (row 1's further accounts) and the directory form File › Join
    /// Room opens count their work in the scene's activity: at the instant the sign-in's server look-up and the form's
    /// search are asked for, each has a task the scene's rest waits for, so the scene cannot come to rest while either is
    /// on its way to a world or, for a sign-in, while its account's store is being written. Built from the test's own
    /// task, their tasks run untracked (`ModelTasks` keeps the activity of the task that built it), the scene rests
    /// beside them, and its waits fail at "@noor:example.net created" or before the directory lists its rooms.
    @Test
    func formsTheSceneOpensCountTheirWorkInItsActivity() async throws {
        // Arrange
        let presenter = DesignScenePresenter.quiet

        // Act
        let run = try await DesignScene.run(cloning: .signedIn, presenter: presenter) { scene, _ in
            let surface = try await scene.addSignIn()
            await scene.rest()
            surface.model.submitServer(scene.worlds.net.baseURL)
            let signingIn = scene.busyTasks()
            try await scene.settleMethods(of: surface.model, "example.net's sign-in methods")
            let directory = try await scene.presentDirectory()
            await scene.rest()
            directory.model.search(text: "", server: nil)
            let searching = scene.busyTasks()
            try await scene.settle("the directory's first page") { directory.model.state.activity == .idle }
            return FormWork(signingIn: signingIn, searching: searching)
        }

        // Assert
        #expect(run.value.signingIn.contains("model"), "\(run.value.signingIn)")
        #expect(run.value.searching.contains("model"), "\(run.value.searching)")
        #expect(run.end.busyTasks == 0 && run.end.liveTasks == 0, "\(run.end)")
    }

    /// A room the scene shows (`DesignScene.show(_:at:in:)`) counts its composer's work in the scene's activity: a
    /// keystroke's draft save sleeps on the scene's clock as a tracked task, so moving the clock past the composer's
    /// draft delay returns with the draft written, with no wait for it. Shown from the test's own task, the composer
    /// keeps the test's untracked activity (`ModelTasks`), its save sleeps untracked, and the scene can come to rest
    /// before the draft is written (row 10's community draft).
    @Test
    func roomsTheSceneShowsCountTheirComposersWorkInItsActivity() async throws {
        // Arrange
        let text = "A draft the scene waits for"

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let room = try await DraftRoom.make(in: scene, session: session)
            await scene.show(room, in: session)
            await scene.rest()
            guard case .room(_, _, let composer) = session.shown else {
                throw CorpusFailure.fabric("the window shows no composer")
            }
            let typed = scene.time.continuous.now.offset
            composer.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            await scene.rest()
            let saves = scene.time.sleepers.filter { $0.clock == .continuous && $0.deadline == typed + DesignCorpus.draftSaveDelay }
            await scene.advance(by: DesignCorpus.draftSaveDelay)
            let drafts = try #require(scene.drafts)
            let read = try await drafts.draft(for: TimelineKey(account: session.surface.key, room: room, thread: .main))
            return ComposerWork(saves: saves.map { $0.label ?? "untracked" }, saved: read != .none)
        }

        // Assert
        #expect(run.value.saves == ["model"], "\(run.value.saves)")
        #expect(run.value.saved)
    }

    /// The worlds park Fabric's long polls instead of answering them empty at their timeout, so ten minutes of the
    /// scene's clock pass Fabric's first-byte deadlines (45 s, then 150 s) and its coordinator counts the server
    /// unreachable: the freshness board, which the runtime feeds, shows Noor's list offline. A move of the corpus's
    /// clock (`DesignCorpus.at(_:)`) ends with each world answering the long polls Fabric left parked, a quiet server's
    /// last empty answer before the instant, so after the same ten minutes Noor's server is answering, her stream live
    /// and her list live, as a render needs (`waitForRenderable()`).
    @Test
    func corpusClockMovesEndWithTheServerAnswering() async throws {
        // Arrange
        let move = DesignCorpus.awakeGap

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let board = try #require(scene.composition.process?.freshness)
            await scene.advance(by: move)
            let parked = board.standing(of: session.surface.key)
            let parkedList = session.listModel.freshness
            try await corpus.at(scene.time.continuous.now.offset + move)
            return BoardAfterMoves(
                parked: parked, parkedList: parkedList, answered: board.standing(of: session.surface.key), answeredList: session.listModel.freshness)
        }

        // Assert
        #expect(run.value.parked == .serverUnreachable, "\(run.value)")
        #expect(run.value.parkedList == .offline, "\(run.value)")
        #expect(run.value.answered == .answering(.live), "\(run.value)")
        #expect(run.value.answeredList == .live, "\(run.value)")
    }

    /// The main window showing the DM with Alice, which her peer and Noor's own sends made over two days, renders as a
    /// real picture in the file it writes (the critic pass): dozens of colours (a blank or one-colour render has one or
    /// two), less than 95 percent of it one flat
    /// fill, the transcript's own area drawn with its messages, and Alice's name among the text drawn.
    @Test
    func renderOfTodaysWindowIsNotBlank() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "todays-window")

        // Act
        let run = try await DesignScene.run(seeding: [.row(.aliceDirect)]) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let room = try #require(manifest.rooms[.aliceDirect])
            await scene.show(room, in: session)
            return try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "alice-direct", appearance: .dark)), into: folder)
        }

        // Assert
        let picture = PixelSummary(run.value.criticPixels)
        let transcript = try #require(run.value.sidecar.views.first { $0.className == "FabricUI.TimelineTableView" })
        let messages = PixelSummary(run.value.criticPixels, in: transcript.frame)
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
        let run = try await DesignScene.run(cloning: .signedIn, beforeLaunch: { _ in watch.look() }) { scene, _ in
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

    /// The contrast sampler over scene renders judges the ink a run declares against the render's pixels: in Alice's
    /// DM rendered dark, her last message with its ink planted white (legible on the dark card) is not flagged, while the
    /// same run planted black (a view that never set its colour draws in the context's black) is; on the light render
    /// the black plant is legible and not flagged. The white plant is what makes the black one count: today's message
    /// views draw context black in dark (W14.2's dark-text bug, routed), so the unplanted run is flagged already, and a
    /// plant the sampler ignored would leave the white case flagged too.
    @Test
    func contrastSamplerFlagsDarkTextOnTheDarkCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "dark-text")
        let plantedText = CorpusText.aliceConversation.last?.text ?? ""

        // Act
        let run = try await DesignScene.run(seeding: [.row(.aliceDirect)]) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let room = try #require(manifest.rooms[.aliceDirect])
            await scene.show(room, in: session)
            var outputs: [RenderOutput] = []
            for appearance in [FabricTestHarness.DesignAppearance.dark, .light] {
                outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "dark-text", appearance: appearance)), into: folder))
            }
            return outputs
        }
        let black = try #require(SRGBColour(hex: "#000000"))
        let white = try #require(SRGBColour(hex: "#FFFFFF"))
        let dark = try #require(run.value.first)
        let light = try #require(run.value.last)
        let darkWhite = DarkInk.plant(white, onRunsContaining: plantedText, in: dark.sidecar)
        let darkBlack = DarkInk.plant(black, onRunsContaining: plantedText, in: dark.sidecar)
        let lightBlack = DarkInk.plant(black, onRunsContaining: plantedText, in: light.sidecar)

        // Assert
        let whiteFlags = DarkInk.lowContrastTexts(in: darkWhite.sidecar, pixels: dark.pixels)
        let blackFlags = DarkInk.lowContrastTexts(in: darkBlack.sidecar, pixels: dark.pixels)
        let lightFlags = DarkInk.lowContrastTexts(in: lightBlack.sidecar, pixels: light.pixels)
        #expect([darkWhite, darkBlack, lightBlack].allSatisfy { $0.changed >= 1 })
        #expect(!whiteFlags.contains { $0.contains(plantedText) }, "\(whiteFlags)")
        #expect(blackFlags.contains { $0.contains(plantedText) }, "\(blackFlags)")
        #expect(!lightFlags.contains { $0.contains(plantedText) }, "\(lightFlags)")
    }

    /// Corpus row 19's "notifications not authorized": a scene composed with a denied presenter selects the
    /// notifications tier, read by the app's own authorization monitor into the health board and chosen by the window once
    /// the clock has moved by the hold after the session's own read of the board landed (`lastRead`, when the hold starts).
    @Test
    func deniedPresenterSelectsTheNotificationsLine() async throws {
        // Arrange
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
            return session.health.selection
        }

        // Assert
        #expect(run.value == expected)
    }

    /// The healthy scene (quiet presenter, nothing failing, recovery set up through the app's own action) selects no
    /// health tier once it is renderable, so the check above tells the composed state apart from the scene's normal one.
    /// An account without recovery is not healthy: its window reminds it to set recovery up (3.20, `recoveryNotSetUp`).
    @Test
    func healthySceneShowsNoHealthLineOrBanner() async throws {
        // Arrange
        let presenter = DesignScenePresenter.quiet

        // Act
        let run = try await DesignScene.run(cloning: .recoverySetUp, presenter: presenter) { scene, corpus in
            let session = corpus.session
            try await scene.waitForRenderable()
            return session.health.selection
        }

        // Assert
        #expect(run.value == .none, "\(run.value)")
    }
}

/// The task a scene's body left alive, kept so the test can end it after the scene's run failed.
final class LeftTask: Sendable {
    /// The task, once started.
    private let state = Mutex<Task<Void, Never>?>(nil)

    /// The task, once started.
    var task: Task<Void, Never>? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// A late hand-off's rests: how many long polls the worlds answered, how the rest ended with the next one held at the
/// gate, the requests the worlds held then, how far the clock moved during that rest, how many requests the gate held
/// and let through, and how the rest ended after.
struct LateHandOff: Sendable, CustomStringConvertible {
    /// The long polls answered.
    let answered: Int
    /// The rest with the request held at the gate.
    let held: DesignRestEnd
    /// The requests the worlds held then.
    let heldByWorlds: Int
    /// How far the clock moved during that rest.
    let clockMoved: Duration
    /// The requests the gate held.
    let atTheGate: Int
    /// The requests it let through.
    let released: Int
    /// The rest after.
    let after: DesignRestEnd

    /// Every field, for a failure's message.
    var description: String {
        "answered \(answered), held \(held) with \(heldByWorlds) held by the worlds, clock moved \(clockMoved), gate held \(atTheGate), "
            + "released \(released), after \(after)"
    }
}

/// The tracked tasks running at the instant a form's work was asked for: a sign-in's server look-up and a directory
/// search.
struct FormWork: Sendable {
    /// The labels of the busy tasks right after the sign-in's look-up was asked for.
    let signingIn: [String]
    /// The labels of the busy tasks right after the directory's search was asked for.
    let searching: [String]
}

/// What a keystroke in a room the scene showed left on the scene's clock, and whether the draft was written once the
/// clock passed the draft delay.
struct ComposerWork: Sendable {
    /// The labels of the sleepers due at the draft delay after the keystroke ("untracked" for an untracked task).
    let saves: [String]
    /// Whether the draft store held a draft right after the clock passed the delay.
    let saved: Bool
}

/// Noor's freshness standing and list freshness after ten minutes of the scene's clock, and after a move of the
/// corpus's clock of the same length.
struct BoardAfterMoves: Sendable {
    /// The standing after the scene's own move, the long poll left parked.
    let parked: StreamStanding
    /// The list's freshness then.
    let parkedList: StreamFreshness
    /// The standing after the corpus's move, which ends with the worlds' answer.
    let answered: StreamStanding
    /// The list's freshness then.
    let answeredList: StreamFreshness
}

/// A room Noor's corpus device creates for a scene's own check, once Fabric's store holds it.
enum DraftRoom {
    /// Creates the room "Drafts" with Noor's corpus device on `example.org` and settles until Fabric's store summarises
    /// it under its name.
    @MainActor
    static func make(in scene: DesignScene, session: AccountSession) async throws -> RoomId {
        let corpus = DesignCorpus(scene: scene, session: session)
        let answer = try await corpus.request(scene.noorAccount, on: scene.worlds.org, .post, "createRoom", body: ["name": "Drafts"])
        guard case .object(let object) = answer, case .string(let id) = object[JSONKey("room_id")] else {
            throw CorpusFailure.world("createRoom answered \(answer)")
        }
        let room = try RoomId(id)
        let readers = session.surface.readers
        let user = session.surface.account.userId
        try await scene.settle("the Drafts room in Fabric's store", untilAsync: {
            (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                try CorpusPresence.holds(.room(room, named: "Drafts"), account: user, in: snapshot)
            }.value) ?? false
        })
        return room
    }
}

/// Plants the dark-text mistake in a render's sidecar: every text run containing a message declares black ink, as a
/// message view that never set its colour draws it in the context's black.
enum DarkInk {
    /// `sidecar` with every run containing `text` declaring `ink`, and how many runs it changed.
    static func plant(_ ink: SRGBColour, onRunsContaining text: String, in sidecar: RenderSidecar) -> PlantedInk {
        var changed = 0
        let views = sidecar.views.map { view in
            view.replacing(
                textRuns: view.textRuns.map { run in
                    guard run.text.contains(text) else {
                        return run
                    }
                    changed += 1
                    return SidecarTextRun(
                        text: run.text, font: run.font, size: run.size, weight: run.weight, ink: .declared(ink), colourRole: run.colourRole, frame: run.frame)
                })
        }
        return PlantedInk(sidecar: sidecar.replacing(views: views), changed: changed)
    }

    /// The texts the contrast sampler flags in `sidecar` over `pixels`.
    static func lowContrastTexts(in sidecar: RenderSidecar, pixels: RenderPixels) -> [String] {
        ContrastSampler.findings(in: sidecar, pixels: pixels).compactMap { finding -> String? in
            if case .lowContrast(let text, _, _, _, _) = finding.problem { text } else { nil }
        }
    }
}

/// A sidecar with the dark-text mistake planted, and how many text runs the plant changed, so a test can tell a plant
/// that found no run (and so proves nothing) from one that did.
struct PlantedInk {
    /// The sidecar with the planted ink.
    let sidecar: RenderSidecar
    /// The text runs the plant changed.
    let changed: Int
}
