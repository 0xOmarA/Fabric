import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// `--clock manual` puts every clock of the host on one manual time source (backbone 3.7; PN 4.4): nothing moves it but
/// an advance, machine sleep moves only the continuous clock, receipts are stamped from the shared epoch, and the
/// coordinator's deadlines run on it, so a held request ends exactly when an advance reaches its deadline.
@Suite(.scratchDirectory)
struct HostManualClockTests {
    /// The boot session every host of these tests reports.
    static let boot = "0123456789abcdef0123456789abcdef"

    /// A host that slept 5 s before launch starts with its continuous clock 5 s ahead and its suspending clock at zero,
    /// and they stay there while the host settles; 60 s of awake time moves both, 30 s of machine sleep only the
    /// continuous one, and a receipt stamped then is the epoch plus the continuous clock's 95 s.
    @Test func manualHostClocksMoveOnlyByAdvancesAndMachineSleepMovesOnlyTheContinuousClock() async throws {
        // Arrange
        let host = try await ComposedHost.build(
            named: "manual-clocks",
            ["--host-role", "agent", "--clock", "manual", "--clock-epoch", "7000000000", "--machine-slept", "5000", "--boot-session", Self.boot])
        let quiescence = try #require(host.environment.quiescence)
        let start = quiescence.reading
        try await quiescence.settle(untilExchanges: nil)
        let settled = quiescence.reading

        // Act
        try await quiescence.advance(by: .seconds(60), asleep: false)
        let awake = quiescence.reading
        try await quiescence.advance(by: .seconds(30), asleep: true)
        let asleep = quiescence.reading
        let stamp = host.environment.runtime.machine.stamp(host.environment.time.source.continuousNow)

        // Assert
        #expect(Self.clocks(start) == [5_000, 0])
        #expect(Self.clocks(settled) == [5_000, 0])
        #expect(Self.clocks(awake) == [65_000, 60_000])
        #expect(Self.clocks(asleep) == [95_000, 60_000])
        let bytes = try #require(HexText.bytes(of: Self.boot))
        #expect(stamp == .machine(MachineReceipt(bootSession: bytes, nanoseconds: 7_000_000_000 + 95_000_000_000)))
    }

    /// A `/versions` read the homeserver holds is still on the wire after 29 999 ms of awake time, its first-byte
    /// deadline the next one 1 ms away; the 30 000th millisecond fires the coordinator's deadline, which withdraws the
    /// request and fails the read as timed out.
    @Test func coordinatorDeadlineOnAManualHostFiresOnlyWhenAnAdvanceReachesIt() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "manual-deadline", ["--host-role", "agent", "--clock", "manual", "--boot-session", Self.boot])
        let quiescence = try #require(host.environment.quiescence)
        let manual = try host.manual
        let coordinator = host.environment.coordinator
        let homeserver = try HomeserverURL(validating: ComposedHost.homeserver)
        let outcome = Mutex<String>("pending")
        let read = manual.activity.root("test.read") {
            do throws(NetworkFailure) {
                _ = try await coordinator.read(
                    GetVersions(), scope: .anonymous(homeserver), options: ReadOptions(base: SendOptions(trace: .random())))
                outcome.withLock { $0 = "answered" }
            } catch {
                outcome.withLock { $0 = "failed: \(error)" }
            }
        }
        _ = await host.server.awaitRequest(RequestPattern(.get, "/_matrix/client/versions"))
        try await quiescence.settle(untilExchanges: 1)

        // Act
        try await quiescence.advance(by: .milliseconds(29_999), asleep: false)
        let before = quiescence.reading
        let heldBefore = host.server.parked.count
        try await quiescence.advance(by: .milliseconds(1), asleep: false)
        let after = quiescence.reading
        await read.value

        // Assert
        #expect(before[member: "exchangesInFlight"] == 1)
        #expect(before[member: "nextDeadline"] == 1)
        #expect(heldBefore == 1)
        #expect(after[member: "exchangesInFlight"] == 0)
        #expect(host.server.exchanges.map(\.disposition) == [.withdrawn])
        #expect(outcome.withLock { $0 }.hasPrefix("failed"))
    }

    /// The system clocks take no epoch and no machine sleep, and refuse the lines that move or settle a manual clock;
    /// `--timing` is no option any more.
    @Test func systemClocksRefuseTheManualClocksOptionsAndLines() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "system-clocks").path(percentEncoded: false)
        let host = try await ComposedHost.build(named: "system-lines", ["--host-role", "agent", "--boot-session", Self.boot])
        let running = try await host.running()

        // Act
        let epoch = Self.refusal(["--host-role", "app", "--root", root, "--clock-epoch", "5"])
        let slept = Self.refusal(["--host-role", "app", "--root", root, "--clock", "system", "--machine-slept", "5"])
        let unknown = Self.refusal(["--host-role", "app", "--root", root, "--clock", "fast"])
        let timing = Self.refusal(["--host-role", "app", "--root", root, "--timing", "production"])
        let advance = await running.send("advanceClock", ["milliseconds": 1])
        let settle = await running.send("settle")
        await running.quit()

        // Assert
        #expect(epoch == .needsManualClock("--clock-epoch"))
        #expect(slept == .needsManualClock("--machine-slept"))
        #expect(unknown == .malformed("--clock", "fast"))
        #expect(timing == .unknown("--timing"))
        #expect(advance[member: "error"][member: "message"] == "advanceClock needs --clock manual")
        #expect(settle[member: "error"][member: "message"] == "settle needs --clock manual")
        #expect(host.environment.quiescence == nil)
    }

    /// A manual app host takes `app.lock` before its control reader starts, so no line could advance a retry: one whose
    /// lock another instance holds is refused at its first attempt with nothing sleeping on its clock, where retries on
    /// that clock would wait forever (the attempt runs in a task the test cancels once the host settled, which ends
    /// such a retry instead of leaving the test waiting).
    @Test func manualAppHostWhoseAppLockAnotherInstanceHoldsIsRefusedAtOnce() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "manual-app-lock", HostSettleTests.manualApp)
        let manual = try host.manual
        let paths = host.environment.options.paths
        let time = host.environment.time
        guard case .acquired(let other) = await RoleLock.acquireApp(paths, retryFor: .zero, time: ManualTimeSource().timeSource) else {
            throw SettleTestFailure.lockNotTaken
        }

        // Act
        let taking = manual.activity.root("test.roleLock") { () -> RoleLockStart in
            do throws(HostStartFailure) {
                try await HostMember.takeRoleLock(.app, paths: paths, time: time).release()
                return .taken
            } catch .roleLockHeld {
                return .refusedAsHeld
            } catch {
                return .failed
            }
        }
        await manual.settle()
        let sleepers = manual.sleeperCount
        taking.cancel()
        let start = await taking.value
        other.release()

        // Assert
        #expect(sleepers == 0)
        #expect(start == .refusedAsHeld)
        #expect(manual.continuous.now.offset == .zero)
    }

    /// The continuous and the suspending clock of a reading, in milliseconds.
    static func clocks(_ reading: JSONValue) -> [JSONValue] {
        [reading[member: "continuous"], reading[member: "suspending"]]
    }

    /// Why `arguments` were refused; `nil` when they parsed.
    static func refusal(_ arguments: [String]) -> HostOptionError? {
        do {
            _ = try HostOptions.parse(arguments)
            return nil
        } catch {
            return error
        }
    }
}

/// How an app host's attempt to take its role lock ended.
enum RoleLockStart: Equatable {
    /// It took the lock.
    case taken
    /// Another instance holds it.
    case refusedAsHeld
    /// The lock file could not be opened or locked.
    case failed
}
