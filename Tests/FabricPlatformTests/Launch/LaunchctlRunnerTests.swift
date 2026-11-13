import FabricPlatform
import FabricRuntime
import Foundation
import Synchronization
import Testing

/// A suite agent job's `launchctl` commands go to the acceptance runner when the launch names its instance's socket
/// (`LaunchctlExecutor`, `LaunchctlRunner`), so the job is not tied to the copy and the copy's quit never makes macOS
/// present its "App Running in Background" notice. No test loads, removes or reads a launchd job, and none binds a
/// socket: the exchange with the real runner is what the acceptance rows run (`scripts/acceptance/kit.py`, whose own
/// checks hold the runner's side).
struct LaunchctlRunnerTests {
    /// A socket of the run's instance folder (the folder holding the data root's folder) is the runner; a relative
    /// path, one that climbs, one of another instance, one too long for a Unix socket address and the instance folder
    /// itself refuse every command; without the variable the process runs `launchctl` itself.
    @Test func aLaunchNamingItsInstancesSocketAsksTheRunnerAndAnyOtherValueRunsNothing() {
        // Arrange
        let root = URL(filePath: "/Volumes/Scratch/acceptance/90/B2/root", directoryHint: .isDirectory)
        let socket = "/Volumes/Scratch/acceptance/90/launchd/socket"
        let long = "/Volumes/Scratch/acceptance/90/" + String(repeating: "x", count: 80) + "/socket"
        let refusedPaths = [
            "Scratch/acceptance/90/launchd/socket", "/Volumes/Scratch/acceptance/90/launchd/../launchd/socket",
            "/Volumes/Scratch/acceptance/91/launchd/socket", "/Volumes/Scratch/acceptance/90/B2/root/launchd/socket", "/socket", "", long,
        ]

        // Act
        let runner = LaunchctlExecutor.suite(forwarded: [LaunchctlExecutor.variable: socket], root: root)
        let direct = LaunchctlExecutor.suite(forwarded: ["FABRIC_DATA_ROOT": root.path(percentEncoded: false)], root: root)
        let refused = refusedPaths.map { LaunchctlExecutor.suite(forwarded: [LaunchctlExecutor.variable: $0], root: root) }
        let instanceRoot = LaunchctlExecutor.suite(
            forwarded: [LaunchctlExecutor.variable: socket], root: URL(filePath: "/Volumes/Scratch/acceptance/90", directoryHint: .isDirectory))

        // Assert
        #expect(runner == .runner(socket: URL(filePath: socket, directoryHint: .notDirectory)))
        #expect(direct == .direct)
        #expect(refused == Array(repeating: .refused, count: refusedPaths.count))
        #expect(instanceRoot == .refused)
        #expect(long.utf8.count > LaunchctlExecutor.longestSocketPath)
        #expect(LaunchctlExecutor.variable == "FABRIC_SUITE_LAUNCHD")
    }

    /// The registration takes its executor from the launch's suite settings, and the job it writes carries the socket,
    /// so the agent's own removal of its job also goes to the runner.
    @Test func theRegistrationAsksTheRunnerAndForwardsItsSocketToTheAgent() {
        // Arrange
        let root = URL(filePath: "/Volumes/Scratch/acceptance/90/B2/root", directoryHint: .isDirectory)
        let launch = [
            "FABRIC_DATA_ROOT": root.path(percentEncoded: false), LaunchctlExecutor.variable: "/Volumes/Scratch/acceptance/90/launchd/socket",
            "HOME": "/Users/someone",
        ]
        let forwarded = LaunchdJobRegistration.forwarded(from: launch)

        // Act
        let registration = LaunchdJobRegistration(label: "app.fabric.acceptance.90.agent", root: root, bundle: .main, forwarded: forwarded)
        let job = LaunchdJobRegistration.job(
            template: ["ProgramArguments": ["Contents/MacOS/Fabric"]], label: registration.label,
            executable: URL(filePath: "/Volumes/Scratch/acceptance/90/apps/x/Fabric.app/Contents/MacOS/Fabric"),
            identifier: "app.fabric.mac.acceptance.90", forwarded: forwarded)

        // Assert
        #expect(registration.executor == .runner(socket: URL(filePath: "/Volumes/Scratch/acceptance/90/launchd/socket", directoryHint: .notDirectory)))
        #expect((job["EnvironmentVariables"] as? [String: String])?[LaunchctlExecutor.variable] == "/Volumes/Scratch/acceptance/90/launchd/socket")
        #expect(forwarded["HOME"] == nil)
    }

    /// A registration whose launch names the runner asks it, with the job's label, file and the socket, and takes the
    /// runner's status as the command's: a listed label is `enabled`, an unlisted one `notRegistered`.
    @Test func aRegistrationOfARunnerLaunchAsksTheRunnerAndTakesItsStatus() async {
        // Arrange
        let root = URL(filePath: "/Volumes/Scratch/acceptance/90/B2/root", directoryHint: .isDirectory)
        let socket = URL(filePath: "/Volumes/Scratch/acceptance/90/launchd/socket", directoryHint: .notDirectory)
        let runner = RecordingRunner(status: 113)
        let registration = LaunchdJobRegistration(
            label: "app.fabric.acceptance.90.agent", root: root, bundle: .main,
            forwarded: [LaunchctlExecutor.variable: socket.path(percentEncoded: false)], ask: runner.ask)

        // Act
        let unlisted = await registration.status()
        runner.answer(0)
        let listed = await registration.status()

        // Assert
        #expect(unlisted == .notRegistered)
        #expect(listed == .enabled)
        let plist = root.appending(path: "app.fabric.acceptance.90.agent.plist")
        #expect(runner.asked() == [Asked(command: .print, label: registration.label, plist: plist, socket: socket),
                                   Asked(command: .print, label: registration.label, plist: plist, socket: socket)])
    }

    /// A request is one JSON line naming the command, the label and the job file; an answer's status is read only
    /// when it fits a process status.
    @Test func aRequestIsOneLineAndOnlyAWellFormedAnswerGivesAStatus() throws {
        // Arrange
        let plist = URL(filePath: "/Volumes/Scratch/acceptance/90/B2/root/app.fabric.acceptance.90.agent.plist")

        // Act
        let line = try #require(LaunchctlRunner.requestLine(.bootstrap, label: "app.fabric.acceptance.90.agent", plist: plist))
        let statuses = ["{\"status\": 0}", "{\"status\": 113}", "{\"status\": 125}", "{\"status\": 99999999999}", "{\"status\": \"0\"}", "{}", "nonsense", ""]
            .map { LaunchctlRunner.status(in: Data($0.utf8)) }

        // Assert
        #expect(String(decoding: line, as: UTF8.self)
            == "{\"command\":\"bootstrap\",\"label\":\"app.fabric.acceptance.90.agent\",\"plist\":\"\(plist.path(percentEncoded: false))\"}\n")
        #expect(statuses == [0, 113, 125, -1, -1, -1, -1, -1])
    }

    /// A runner that is not listening gives no status, a socket path too long for an address is never tried, and a
    /// refused executor runs nothing: the label then counts as not registered, and this process never runs
    /// `launchctl` itself in its place.
    @Test func noRunnerALongPathAndARefusedExecutorGiveNoStatus() async {
        // Arrange
        let plist = URL(filePath: "/Volumes/Scratch/acceptance/90/B2/root/app.fabric.acceptance.90.agent.plist")
        let missing = URL(filePath: "/Volumes/Scratch/acceptance/90/launchd/socket", directoryHint: .notDirectory)
        let long = URL(filePath: "/Volumes/" + String(repeating: "x", count: 120) + "/socket", directoryHint: .notDirectory)
        let runner = RecordingRunner(status: 0)
        let refused = LaunchdJobRegistration(
            label: "app.fabric.acceptance.90.agent", root: URL(filePath: "/Volumes/Scratch/acceptance/90/B2/root", directoryHint: .isDirectory),
            bundle: .main, forwarded: [LaunchctlExecutor.variable: "relative/launchd/socket"], ask: runner.ask)

        // Act
        let unanswered = LaunchctlRunner.request(.print, label: "app.fabric.acceptance.90.agent", plist: plist, socket: missing)
        let tooLong = LaunchctlRunner.request(.print, label: "app.fabric.acceptance.90.agent", plist: plist, socket: long)
        let status = await refused.status()

        // Assert
        #expect(unanswered == LaunchctlRunner.unanswered)
        #expect(tooLong == LaunchctlRunner.unanswered)
        #expect(refused.executor == .refused)
        #expect(status == .notRegistered)
        #expect(runner.asked().isEmpty)
    }
}

/// One request a `RecordingRunner` was asked.
private struct Asked: Equatable, Sendable {
    let command: LaunchctlCommand
    let label: String
    let plist: URL
    let socket: URL
}

/// The runner's side for a test: records each request and answers it with the status it holds.
private final class RecordingRunner: Sendable {
    /// The requests, in order.
    private let requests = Mutex<[Asked]>([])
    /// The status of the next requests.
    private let status: Mutex<Int32>

    init(status: Int32) {
        self.status = Mutex(status)
    }

    /// Answers the following requests with `status`.
    func answer(_ status: Int32) {
        self.status.withLock { $0 = status }
    }

    /// The requests so far.
    func asked() -> [Asked] {
        requests.withLock { $0 }
    }

    /// The `LaunchctlRunner.Ask` that records and answers.
    var ask: LaunchctlRunner.Ask {
        { [self] command, label, plist, socket in
            requests.withLock { $0.append(Asked(command: command, label: label, plist: plist, socket: socket)) }
            return status.withLock { $0 }
        }
    }
}
