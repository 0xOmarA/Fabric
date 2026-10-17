import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `app.*` scenarios a bench bundle drives (ES 1.10, ES-S4), run in process over the production composition with a
/// short pacing: each drives the window as its bench run does and writes a result with the samples the launcher's
/// budget reads. The budgets themselves are checked on the bundle (`AppRoleGuiTests`), where the times are release
/// times on the owner's Mac.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct PerfScenarioTests {
    /// The short pacing of these runs.
    static let pacing = PerfScenarioPacing(samples: 3, gap: .milliseconds(10), settle: .milliseconds(20), run: .milliseconds(300))
    /// The period of the display the hand-driven frames stand in for: 100 refreshes a second.
    static let refreshMilliseconds: UInt16 = 10

    /// `app.roomSwitchWarm` shows every room once and then measures one switch per sample, each ending at the refresh
    /// that shows the room's rows.
    @Test func roomSwitchWarmMeasuresEachSwitchToTheRefreshThatShowsTheRows() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.roomSwitchWarm, rooms: 3, messages: 5)

        // Act
        let result = try await run.result()

        // Assert
        #expect(try result.decode([String].self, at: "switchSamples").count == 3)
        #expect(UInt64(try result.decode(String.self, at: "switchP95")) ?? 0 > 0)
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
    /// the machine is, and every one of them is recorded.
    @Test func scrollReportsRefreshIntervalsAndWorkWhileScrolling() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.scroll10k, rooms: 1, messages: 200)

        // Act
        let result = try await run.result()
        let intervals = try result.decode([String].self, at: "intervalSamples")
        let work = try result.decode([String].self, at: "workSamples")

        // Assert
        #expect(intervals.count >= 30)
        #expect(work.count == intervals.count + 1)
        #expect(result[JSONKey("framesOver16ms")] != nil)
    }

    /// `app.typing` types ten keystrokes per sample and records sends in the other room meanwhile.
    @Test func typingMeasuresEachKeystrokeWhileSendsAreRecordedElsewhere() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.typing, rooms: 2, messages: 3)

        // Act
        let result = try await run.result()
        let intents = try await run.scene.intentKinds(of: run.account.key)

        // Assert
        #expect(try result.decode([String].self, at: "keystrokeSamples").count == 30)
        #expect(intents.contains("sync.sendRoomEvent"))
    }

    /// `app.sendEcho` measures each send from Return to the refresh that shows its echo.
    @Test func sendEchoMeasuresEachSendToItsEchoRow() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.sendEcho, rooms: 1, messages: 3)

        // Act
        let result = try await run.result()

        // Assert
        #expect(try result.decode([String].self, at: "echoSamples").count == 3)
    }

    /// `app.idleCPU` reports the CPU and wall time of its three phases.
    @Test func idleReportsTheCPUTimeOfEachPhase() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.idleCPU, rooms: 2, messages: 1)

        // Act
        let result = try await run.result()
        let walls = try ["frontmost", "occluded", "minimised"].map { UInt64(try result.member(JSONKey($0)).decode(String.self, at: "wallNanoseconds")) ?? 0 }

        // Assert
        #expect(walls.allSatisfy { $0 >= 300_000_000 })
    }

    /// `app.memory` reads the process's footprint with `/usr/bin/footprint` once a room is shown.
    @Test func memoryReadsTheFootprintOnceARoomIsShown() async throws {
        // Arrange
        let run = try await ScenarioRun.start(.memory, rooms: 2, messages: 2)

        // Act
        let result = try await run.result()

        // Assert
        #expect(try result.decode(Int64.self, at: "physicalFootprintBytes") > 10_000_000)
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

    /// `app.mediaScroll` scrolls a room of photos and voice messages to its oldest row and back, and reports the footprint
    /// before, at its peak and after, with the most media interest held at once beside the rows one screen shows: the
    /// interest stays within a few screens of the viewport.
    @Test func mediaScrollWalksTheMediaRoomBothWaysAndReportsFootprintAndInterest() async throws {
        // Arrange
        let run = try await ScenarioRun.startMedia(photosAndVoices: 150)

        // Act
        let result = try await run.result()
        let held = try result.decode(Int64.self, at: "maxHeldInterest")
        let perScreen = try result.decode(Int64.self, at: "rowsPerScreen")

        // Assert
        #expect(try result.decode(Bool.self, at: "reachedOldest"))
        #expect(try result.decode(Bool.self, at: "reachedNewest"))
        #expect(try result.decode(Int64.self, at: "rows") >= 300)
        #expect(held > 0)
        #expect(held <= 5 * perScreen)
        #expect(try result.decode(Int64.self, at: "peakFootprintBytes") >= result.decode(Int64.self, at: "startFootprintBytes"))
        #expect(try result.decode(Int64.self, at: "endFootprintBytes") > 0)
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

    /// Seeds one room of `count` photos and `count` voice messages, alternating, and starts the composition driving
    /// `app.mediaScroll` with a pacing whose scroll may run long enough to walk the room both ways.
    static func startMedia(photosAndVoices count: Int) async throws -> ScenarioRun {
        let scene = try AppScene()
        let account = try await scene.signIn()
        let room = try RoomId("!media:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Media")], in: account.key)
        let messages = (0..<count).flatMap { index in
            [
                SceneMessage(
                    room: room, id: "$photo\(index):fabric.test", type: "m.room.message",
                    content: #"{"msgtype":"m.image","body":"photo\#(index).jpg","url":"mxc://fabric.test/photo\#(index)","info":{"mimetype":"image/jpeg","w":4000,"h":3000,"size":3500000}}"#,
                    timestamp: 1_700_000_100_000 + Int64(index) * 2_000),
                SceneMessage(
                    room: room, id: "$voice\(index):fabric.test", type: "m.room.message",
                    content: #"{"msgtype":"m.audio","body":"voice\#(index).ogg","url":"mxc://fabric.test/voice\#(index)","info":{"mimetype":"audio/ogg","duration":4000,"size":20000},"org.matrix.msc3245.voice":{},"org.matrix.msc1767.audio":{"duration":4000,"waveform":[0,256,512,768,1024,512,256,0]}}"#,
                    timestamp: 1_700_000_101_000 + Int64(index) * 2_000),
            ]
        }
        try await scene.sync(messages, in: account.key)
        let pacing = PerfScenarioPacing(samples: 1, gap: .milliseconds(10), settle: .milliseconds(20), run: .seconds(10))
        let launch = scene.composition(
            scenario: .mediaScroll, root: try TestScratch.newFolder(named: "perf-root"), pacing: pacing,
            pace: .fixed(try RefreshPeriod(milliseconds: PerfScenarioTests.refreshMilliseconds)))
        let run = scene.launch(launch.composition)
        return ScenarioRun(scene: scene, account: account, launch: launch, run: run)
    }

    /// Seeds `rooms` rooms of `messages` messages each and starts the composition driving `scenario` over hand-driven
    /// refreshes dated `PerfScenarioTests.refreshMilliseconds` apart.
    static func start(_ scenario: PerfScenarioName, rooms: Int, messages: Int) async throws -> ScenarioRun {
        let scene = try AppScene()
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

    /// Runs frames until the result is written, quits, and returns the result.
    func result() async throws -> JSONView {
        let path = launch.recording.result.path(percentEncoded: false)
        await scene.settle { FileManager.default.fileExists(atPath: path) }
        _ = await scene.quit(launch.composition, run: run)
        return try JSONDocument.parse(try Data(contentsOf: launch.recording.result)).root
    }
}
