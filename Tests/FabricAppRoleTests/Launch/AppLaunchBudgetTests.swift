import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// ES-B1 `app.coldLaunch` measured in process, in release (`scripts/test.sh bench`): 2,000 cached rooms, the network
/// down, from the composition's start to the first frame with the room list populated: p50 under 250 ms, p95 under
/// 350 ms, and no request before the paint.
///
/// Weaker oracle than the bundled app's scenario (`--perf-scenario app.coldLaunch`, the `gui` suite's
/// `AppRoleGuiTests`, ES-S4), which measures from the launcher's `CLOCK_UPTIME_RAW` reading and so includes process
/// start and dyld: here the process already runs and the window is never on screen (frames are the scheduler's
/// hand-driven refreshes); the launch work measured (opening the registry, `agent.sqlite`, `ui.sqlite` and the reader
/// pool, the custody check, the first page of rooms, the first frame) is the same code.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct AppLaunchBudgetTests {
    /// The measured launches.
    static let runs = 12
    /// Launches before measuring (caches of the file system and of SQLite warm up).
    static let warmUps = 3

    /// ES-B1: launching on 2,000 cached rooms draws the first frame within budget, every time with zero requests.
    @Test func coldLaunchOfTwoThousandRoomsDrawsTheFirstFrameWithinBudget() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        for start in stride(from: 0, to: 2_000, by: 500) {
            let rooms = try (start..<(start + 500)).map { SceneRoom(room: try RoomId("!budget\($0):fabric.test"), name: "Room \($0)") }
            try await scene.join(rooms, in: account.key)
            try await scene.sync(
                rooms.map { .text("$last-\($0.room.rawValue.dropFirst()):fabric.test", in: $0.room, body: "latest message", at: 1_700_000_100_000) },
                in: account.key)
        }
        let clock = ContinuousClock()
        var samples: [Duration] = []
        var requestsBeforePaint: [Int] = []
        var rooms: [Int] = []

        // Act
        for index in 0..<(Self.warmUps + Self.runs) {
            let milestones = RecordedMilestones()
            let composition = scene.composition(recording: milestones)
            let requestsBefore = scene.transport.count
            let started = clock.now
            let run = scene.launch(composition)
            await scene.settle { milestones.index(of: "firstFrame") != nil }
            let elapsed = clock.now - started
            let requests = scene.transport.count - requestsBefore
            let shown = composition.window?.session?.list.displayed.count ?? 0
            _ = await scene.quit(composition, run: run)
            composition.window?.close()
            if index >= Self.warmUps {
                samples.append(elapsed)
                requestsBeforePaint.append(requests)
                rooms.append(shown)
            }
        }

        // Assert
        #expect(Self.percentile(0.5, of: samples) < .milliseconds(250), "\(samples.sorted())")
        #expect(Self.percentile(0.95, of: samples) < .milliseconds(350), "\(samples.sorted())")
        #expect(requestsBeforePaint.allSatisfy { $0 == 0 })
        #expect(rooms.allSatisfy { $0 == RoomListModel.pageRows })
    }

    /// The `quantile` of `samples` (nearest rank).
    static func percentile(_ quantile: Double, of samples: [Duration]) -> Duration {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else {
            return .zero
        }
        let rank = Int((Double(sorted.count) * quantile).rounded(.up)) - 1
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
}
