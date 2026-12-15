import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The `app.*` scenarios a bench bundle drives (ES 1.10, ES-S4), run in process over the production composition with a
/// short pacing: each drives the window as its bench run does and writes a result with the samples the launcher's
/// budget reads. The scene runs on its manual clock: the driver's pauses sleep on it and `ScenarioRun.result()` passes
/// each deadline in turn, its readings (`SceneClockReadings`) are that clock and its refreshes are dated by the frame
/// meter's fixed pace, so every count below, and every figure the clock alone decides, is exact on any machine. The
/// bench bundle's figures (`AppRoleGuiTests`) are only reported.
@MainActor
@Suite(.scratchDirectory)
struct PerfScenarioTests {
    /// The short pacing of these runs.
    static let pacing = PerfScenarioPacing(samples: 3, gap: .milliseconds(10), settle: .milliseconds(20), run: .milliseconds(300))
    /// The period of the display the hand-driven frames stand in for: 100 refreshes a second.
    static let refreshMilliseconds: UInt16 = 10
    /// The photos of the media room: a room longer than nine screens, so interest asked for four screens ahead, and
    /// interest never released, hold more photo rows than a seven-screen band crosses.
    static let mediaPhotos = 45

    /// `app.roomSwitchWarm` shows every room once and then measures one switch per sample, each ending at the refresh
    /// that shows the room's rows.
    @Test func roomSwitchWarmMeasuresEachSwitchToTheRefreshThatShowsTheRows() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.roomSwitchWarm, rooms: 3, messages: 5)

        // Act
        let result = try await run.result()

        // Assert
        #expect(try result.decode([String].self, at: "switchSamples").count == 3)
        #expect(try result.decode(String.self, at: "scenario") == "app.roomSwitchWarm")
    }

    /// `app.roomSwitchCold` opens every listed room once.
    @Test func roomSwitchColdOpensEveryRoomOnce() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.roomSwitchCold, rooms: 4, messages: 3)

        // Act
        let result = try await run.result()

        // Assert
        #expect(try result.decode([String].self, at: "switchSamples").count == 4)
    }

    /// `app.scroll10k` scrolls the timeline at its fixed speed and reports the display link's intervals and each
    /// refresh's work while it scrolls: a 300 ms run over refreshes dated 10 ms apart lasts 31 refreshes however busy
    /// the machine is, and every one of them is recorded: 31 work samples and the 30 intervals between them, exactly, so
    /// a refresh recorded twice or one missed fails.
    @Test func scrollReportsRefreshIntervalsAndWorkWhileScrolling() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.scroll10k, rooms: 1, messages: 200)

        // Act
        let result = try await run.result()
        let intervals = try result.decode([String].self, at: "intervalSamples")
        let work = try result.decode([String].self, at: "workSamples")

        // Assert
        #expect(intervals.count == 30)
        #expect(work.count == 31)
        #expect(result[JSONKey("framesOver16ms")] != nil)
    }

    /// `app.typing` types ten keystrokes per sample, one every 33 ms of the scene's clock, while it records sends into
    /// the other room: thirty keystroke samples, and the load's sends stored as send intents of the other room.
    @Test func typingRecordsThirtyKeystrokesOnTheSceneClockWhileLoadSendsAreStored() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.typing, rooms: 2, messages: 3)

        // Act
        let result = try await run.result(quitting: false)
        let intents = try await run.scene.intentKinds(of: run.account.key)
        await run.quit()

        // Assert
        #expect(try result.decode([String].self, at: "keystrokeSamples").count == 30)
        #expect(intents.contains("sync.sendRoomEvent"))
    }

    /// `app.sendEcho` measures one send per sample, each ending at the refresh that shows its echo row.
    @Test func sendEchoRecordsOneSampleForEachSendItsEchoRowShowed() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.sendEcho, rooms: 1, messages: 3)

        // Act
        let result = try await run.result()

        // Assert
        #expect(try result.decode([String].self, at: "echoSamples").count == 3)
    }

    /// `app.idleCPU` reports the CPU and wall time of its three phases; each phase's wall time is the span of the scene's
    /// clock over the phase's pause (`pacing.run`, 300 ms), exactly, and the readings' CPU time never moves.
    @Test func idleCPUReportsCPUAndWallTimeForEachOfItsThreePhases() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.idleCPU, rooms: 2, messages: 1)

        // Act
        let result = try await run.result()
        let phases = try ["frontmost", "occluded", "minimised"].map { name in
            try result.member(JSONKey(name))
        }

        // Assert
        #expect(try phases.map { UInt64(try $0.decode(String.self, at: "cpuNanoseconds")) } == [0, 0, 0])
        #expect(try phases.map { UInt64(try $0.decode(String.self, at: "wallNanoseconds")) } == [300_000_000, 300_000_000, 300_000_000])
        #expect(try result.decode(Bool.self, at: "activated") == false)
    }

    /// The idle scenario activates the app for its frontmost phase only on screen and only when the run does not ask
    /// for the built-in display: such a run never takes the focus of someone at the Mac.
    @Test func idleActivatesTheAppOnlyOnScreenAndOnlyWithoutTheBuiltInRequest() {
        // Arrange
        let cases = [(true, false), (true, true), (false, false), (false, true)]

        // Act
        let answers = cases.map { PerfScenarioDriver.activatesForIdle(onScreen: $0.0, runAsksForBuiltin: $0.1) }

        // Assert
        #expect(answers == [true, false, false, false])
    }

    /// ES-B11 on screen brings the app to the front, floats a window over it and sends it to the Dock: only with the
    /// owner at the Mac. Unattended on screen it is refused, before anything is opened or activated, and offscreen (these
    /// in-process runs) nothing is brought forward whoever is there.
    @Test func idleCPUTakesTheFocusOnScreenOnlyWithTheOwnerAtTheMac() {
        // Arrange
        let offscreen = SurfacePresentation.offscreen(SurfaceRecorder())

        // Act
        let attended = IdleFront(presentation: .onScreen, attendance: .ownerPresent)
        let unattended = IdleFront(presentation: .onScreen, attendance: .unattended)
        let inProcess = [IdleFront(presentation: offscreen, attendance: .unattended), IdleFront(presentation: offscreen, attendance: .ownerPresent)]

        // Assert
        #expect(attended == .broughtForward)
        #expect(unattended == .refused)
        #expect(inProcess == [.offscreen, .offscreen])
    }

    /// `app.mediaScroll` walks a room of 45 portrait photos from its newest row to its oldest and back over refreshes
    /// dated a fixed period apart, and every row of the room is shown on the way. Interest is asked for within two
    /// screens ahead of the viewport and released beyond four behind it (C78), so the most interest the window held at
    /// once is at most the photo rows one band of seven screens (two ahead, the visible one, four behind) crosses
    /// anywhere in the room, counted in the timeline's own row frames, not a footprint. Interest asked for four screens
    /// ahead holds the photos of a nine-screen band, and interest never released holds all 45: the room is longer than
    /// nine screens, so both exceed the bound. The footprint figures are only reported.
    @Test func mediaScrollRequestsInterestWithinTwoScreensByCount() async throws {
        // Arrange
        let run = try await ScenarioRun.startMedia(photos: Self.mediaPhotos)

        // Act
        let result = try await run.result(quitting: false)
        let table = try #require(run.launch.composition.window?.timeline.table)
        let screen = table.visibleRect.height
        let photoRows = try #require(run.launch.composition.window?.timeline.displayed).indices.compactMap { index -> NSRect? in
            guard case .media(let media)? = run.launch.composition.window?.timeline.displayed[index].content, media.kind == .image else {
                return nil
            }
            return table.rect(ofRow: index)
        }
        await run.quit()
        let held = try result.decode(Int64.self, at: "maxHeldInterest")
        let rows = try result.decode(Int64.self, at: "rows")
        let sevenScreens = Self.mostRows(of: photoRows, crossedByABandOf: 7 * screen)
        let nineScreens = Self.mostRows(of: photoRows, crossedByABandOf: 9 * screen)

        // Assert
        #expect(try result.decode(Bool.self, at: "reachedOldest"))
        #expect(try result.decode(Bool.self, at: "reachedNewest"))
        #expect(rows == Int64(Self.mediaPhotos) + 2, "the photos, their day separator and the history-visibility boundary above them")
        #expect(photoRows.count == Self.mediaPhotos)
        #expect(held > 0)
        #expect(held <= Int64(sevenScreens), "held \(held), a seven-screen band crosses \(sevenScreens) photo rows of \(screen) pt screens")
        #expect(sevenScreens < nineScreens, "the room is too short for interest asked for four screens ahead to exceed the bound")
        #expect(nineScreens < Self.mediaPhotos, "the room is too short for interest never released to exceed a nine-screen band")
        #expect(result[JSONKey("startFootprintBytes")] != nil)
        #expect(result[JSONKey("peakFootprintBytes")] != nil)
        #expect(result[JSONKey("endFootprintBytes")] != nil)
    }

    /// `app.threadOpen` opens every thread whose root the first room shows once, cold, each sample ending at the refresh
    /// that shows a reply in the card, then opens the last ones again, one warm sample per pacing sample; the card is
    /// closed after each open, so the window ends with no thread card.
    @Test func threadOpenMeasuresEveryThreadColdThenTheLastOnesWarm() async throws {
        // Arrange
        let run = try await ScenarioRun.startThreads(Self.threads, replies: 3)

        // Act
        let result = try await run.result(quitting: false)
        let window = try #require(run.launch.composition.window)
        let cardOpen = window.split.isRightCardShown || window.threadCard.timeline.model != nil
        await run.quit()

        // Assert
        try #require(result[JSONKey("error")] == nil, "\(String(describing: try? result.decode(String.self, at: "error")))")
        #expect(try result.decode([String].self, at: "coldSamples").count == Self.threads)
        #expect(try result.decode([String].self, at: "warmSamples").count == Self.pacing.samples)
        #expect(try result.decode(String.self, at: "scenario") == "app.threadOpen")
        #expect(!cardOpen)
    }

    /// The threads of the `app.threadOpen` room.
    static let threads = 4

    /// `app.firstSyncLargeAccount` (ES-B18) on a root with no account: the sign-in form is given the root's server, user
    /// and password, the server issues a token, the account's first sync brings 61 rooms, and the result says the room
    /// list showed its first page of 60 rooms in the window (the rooms counted in the list's rows, not in the store) and
    /// the store became `initialized`, both after the token; the account the window then shows is the one signed in.
    @Test func firstSyncSignsInAtTheFormAndTimesTheFirstPageOnScreenAndInitialized() async throws {
        // Arrange
        let run = try await FirstSyncScenarioRun.start(rooms: 61)

        // Act
        let result = try await run.result()
        let shown = run.launch.composition.window?.session?.surface.account.userId
        let shownRooms = run.launch.composition.window?.session?.list.displayed.count
        let paths = run.scene.transport.paths
        await run.quit()

        // Assert
        #expect(result[JSONKey("error")] == nil, "\(String(describing: try? result.decode(String.self, at: "error")))")
        #expect(try result.decode(Int64.self, at: "roomsShown") == 60)
        #expect(try UInt64(result.decode(String.self, at: "tokenUptimeNanoseconds")) != nil)
        #expect(try UInt64(result.decode(String.self, at: "firstRoomsNanoseconds")) != nil)
        #expect(try UInt64(result.decode(String.self, at: "initializedNanoseconds")) != nil)
        #expect(shown == AppScene.me)
        #expect(shownRooms == 60)
        #expect(paths.contains("/_matrix/client/v3/login"))
    }

    /// An unknown scenario name is refused as unknown, so a launcher never waits for a run that cannot happen.
    @Test func unknownScenarioNamesAreRefusedAsUnknown() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "perf-root")

        // Act
        let unknown = PerfScenarioRecording(base: RecordedMilestones(), name: "app.nothing", root: root) {}
        let unknownResult = try JSONDocument.parse(try Data(contentsOf: unknown.result)).root

        // Assert
        #expect(try unknownResult.decode(String.self, at: "error") == "unknown scenario")
    }

    /// The most of `rows` (frames in the timeline's flipped coordinates) one band `height` tall crosses anywhere: the
    /// rows a band crosses change only at their edges, and a band whose bottom edge lies just past a row's top edge
    /// crosses the most of any band over that edge, so the bands so placed for each row cover every count there is.
    static func mostRows(of rows: [NSRect], crossedByABandOf height: CGFloat) -> Int {
        let inside: CGFloat = 1.0 / 1024
        return rows.map { row in
            let band = NSRect(x: row.minX, y: row.minY + inside - height, width: row.width, height: height)
            return rows.filter { $0.intersects(band) }.count
        }.max() ?? 0
    }
}

/// A composition driving one scenario over a seeded account until its result is written.
@MainActor
struct ScenarioRun {
    /// The scene.
    let scene: AppScene
    /// The account.
    let account: RegisteredAccount
    /// The launch.
    let launch: ScenarioLaunch
    /// Its run.
    let run: Task<AppRunEnd, Never>

    /// Seeds one room of `count` portrait photos and starts the composition driving `app.mediaScroll` with a pacing whose
    /// scroll may run long enough to walk the room both ways.
    static func startMedia(photos count: Int) async throws -> ScenarioRun {
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let room = try RoomId("!media:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Media")], in: account.key)
        let messages = (0..<count).map { index in
            SceneMessage(
                room: room, id: "$photo\(index):fabric.test", type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"photo\#(index).jpg","url":"mxc://fabric.test/photo\#(index)","info":{"mimetype":"image/jpeg","w":3000,"h":4000,"size":3500000}}"#,
                timestamp: 1_700_000_100_000 + Int64(index) * 2_000)
        }
        try await scene.sync(messages, in: account.key)
        let pacing = PerfScenarioPacing(samples: 1, gap: .milliseconds(10), settle: .milliseconds(20), run: .seconds(2))
        let launch = scene.composition(
            scenario: .mediaScroll, root: try TestScratch.newFolder(named: "perf-root"), pacing: pacing,
            pace: .fixed(try RefreshPeriod(milliseconds: PerfScenarioTests.refreshMilliseconds)))
        let run = scene.launch(launch.composition)
        return ScenarioRun(scene: scene, account: account, launch: launch, run: run)
    }

    /// Seeds one room whose `count` messages each root a thread of `replies` replies from Alice, placed in each thread's
    /// order as the sync engine places live thread replies, beside a second room, and starts the composition driving
    /// `app.threadOpen`.
    static func startThreads(_ count: Int, replies: Int) async throws -> ScenarioRun {
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let room = try RoomId("!threads:fabric.test")
        let other = try RoomId("!quiet:fabric.test")
        // The scenario opens the first room in Home, which lists rooms alphabetically.
        try await scene.join([SceneRoom(room: room, name: "Threads"), SceneRoom(room: other, name: "Waiting")], in: account.key)
        var messages = [SceneMessage.text("$quiet:fabric.test", in: other, body: "quiet", at: 1_700_000_000_000)]
        var live: [ThreadLiveReply] = []
        for thread in 0..<count {
            let root = "$root\(thread):fabric.test"
            messages.append(SceneMessage.text(root, in: room, body: "thread \(thread)", at: 1_700_000_100_000 + Int64(thread) * 10_000))
            for reply in 0..<replies {
                let id = "$reply\(thread)-\(reply):fabric.test"
                messages.append(
                    SceneMessage(
                        room: room, id: id, type: "m.room.message",
                        content: #"{"msgtype":"m.text","body":"reply \#(reply)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}}"#,
                        timestamp: 1_700_000_100_000 + Int64(thread) * 10_000 + Int64(reply + 1) * 1_000))
                live.append(ThreadLiveReply(event: try EventId(id), root: try EventId(root)))
            }
        }
        try await scene.sync(messages, in: account.key)
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        let replies = live
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive(replies, batch: batch, in: &txn)
        }
        let launch = scene.composition(
            scenario: .threadOpen, root: try TestScratch.newFolder(named: "perf-root"), pacing: PerfScenarioTests.pacing,
            pace: .fixed(try RefreshPeriod(milliseconds: PerfScenarioTests.refreshMilliseconds)))
        let run = scene.launch(launch.composition)
        return ScenarioRun(scene: scene, account: account, launch: launch, run: run)
    }

    /// Seeds `rooms` rooms of `messages` messages each and starts the composition driving `scenario` over hand-driven
    /// refreshes dated `PerfScenarioTests.refreshMilliseconds` apart.
    static func start(_ scenario: PerfScenarioName, rooms: Int, messages: Int) async throws -> ScenarioRun {
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let ids = try (0..<rooms).map { try RoomId("!perf\($0):fabric.test") }
        try await scene.join(ids.enumerated().map { SceneRoom(room: $0.element, name: "Perf \($0.offset)") }, in: account.key)
        let texts = ids.enumerated().flatMap { index, room in
            (0..<messages).map { SceneMessage.text("$p\(index)-\($0):fabric.test", in: room, body: "message \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) }
        }
        try await scene.sync(texts, in: account.key)
        let launch = scene.composition(
            scenario: scenario, root: try TestScratch.newFolder(named: "perf-root"), pacing: PerfScenarioTests.pacing,
            pace: .fixed(try RefreshPeriod(milliseconds: PerfScenarioTests.refreshMilliseconds)))
        let run = scene.launch(launch.composition)
        return ScenarioRun(scene: scene, account: account, launch: launch, run: run)
    }

    /// The most clock deadlines a scenario run passes before its result is written: its pauses, plus the timers of the
    /// composition that come due meanwhile.
    static let deadlines = 2_000

    /// Runs the scenario until its result is written, passing each clock deadline in turn whenever the scene is at rest,
    /// quits unless `quitting` says otherwise, and returns the result.
    func result(quitting: Bool = true) async throws -> JSONView {
        let path = launch.recording.result.path(percentEncoded: false)
        await scene.run(until: { FileManager.default.fileExists(atPath: path) }, passingAtMost: Self.deadlines)
        if quitting {
            await quit()
        }
        return try JSONDocument.parse(try Data(contentsOf: launch.recording.result)).root
    }

    /// Quits the composition and waits for its run to end.
    func quit() async {
        _ = await scene.quit(launch.composition, run: run)
    }
}

/// A composition driving `app.firstSyncLargeAccount` on a Mac with no account, over the held wire answering as a
/// homeserver with a password sign-in and a first sync of a number of rooms.
@MainActor
struct FirstSyncScenarioRun {
    /// The scene.
    let scene: AppScene
    /// The launch.
    let launch: ScenarioLaunch
    /// Its run.
    let run: Task<AppRunEnd, Never>

    /// Scripts discovery, the password sign-in of `@me:fabric.test` and a first `/sync` of `count` rooms (each with
    /// Alice and the account joined and one message from Alice) and its joined rooms, writes the scenario's sign-in into
    /// its root, and starts the composition.
    static func start(rooms count: Int) async throws -> FirstSyncScenarioRun {
        let scene = try AppScene()
        let transport = scene.transport
        let unrecognized = #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#
        transport.answer(.get, "/.well-known/matrix/client", status: 404, body: unrecognized)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: unrecognized)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        transport.answer(
            .post, "/_matrix/client/v3/login", status: 200, body: #"{"user_id":"@me:fabric.test","access_token":"issued-token","device_id":"NEWDEVICE"}"#)
        let rooms = (0..<count).map { "!first\($0):fabric.test" }
        transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: Self.firstSync(rooms))
        transport.answer(
            .get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[\#(rooms.map { "\"\($0)\"" }.joined(separator: ","))]}"#)
        let root = try TestScratch.newFolder(named: "perf-root")
        let signIn = #"{"server":"https://offline.invalid","user":"me","password":"secret"}"#
        try Data(signIn.utf8).write(to: root.appending(path: FirstSyncSignIn.fileName))
        let launch = scene.composition(
            scenario: .firstSyncLargeAccount, root: root, pacing: PerfScenarioTests.pacing,
            pace: .fixed(try RefreshPeriod(milliseconds: PerfScenarioTests.refreshMilliseconds)))
        let run = scene.launch(launch.composition)
        return FirstSyncScenarioRun(scene: scene, launch: launch, run: run)
    }

    /// A first `/sync` response joining `rooms`, each with its create event, power levels, both members and one message.
    static func firstSync(_ rooms: [String]) -> String {
        let alice = AppScene.alice.rawValue
        let me = AppScene.me.rawValue
        let joined = rooms.enumerated().map { index, room in
            let state = [
                Self.event("$create\(index)", type: "m.room.create", key: "", sender: alice, content: #"{"room_version":"11"}"#),
                Self.event("$power\(index)", type: "m.room.power_levels", key: "", sender: alice, content: #"{"users":{"\#(alice)":100}}"#),
                Self.event("$alice\(index)", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
                Self.event("$me\(index)", type: "m.room.member", key: me, sender: me, content: #"{"membership":"join"}"#),
            ]
            let message =
                #"{"event_id":"$hello\#(index)","type":"m.room.message","sender":"\#(alice)","origin_server_ts":\#(1_700_000_001_000 + index),"content":{"msgtype":"m.text","body":"hello \#(index)"}}"#
            return #""\#(room)":{"summary":{"m.joined_member_count":2,"m.invited_member_count":0},"state":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(message)],"limited":false,"prev_batch":"p\#(index)"}}"#
        }
        return #"{"next_batch":"s1","rooms":{"join":{\#(joined.joined(separator: ","))}}}"#
    }

    /// A state event at a fixed server time.
    private static func event(_ id: String, type: String, key: String, sender: String, content: String) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1700000000000,"content":\#(content)}"#
    }

    /// Runs the scenario until its result is written and returns it.
    func result() async throws -> JSONView {
        let path = launch.recording.result.path(percentEncoded: false)
        await scene.run(until: { FileManager.default.fileExists(atPath: path) }, passingAtMost: ScenarioRun.deadlines)
        return try JSONDocument.parse(try Data(contentsOf: launch.recording.result)).root
    }

    /// Quits the composition and waits for its run to end.
    func quit() async {
        _ = await scene.quit(launch.composition, run: run)
    }
}
