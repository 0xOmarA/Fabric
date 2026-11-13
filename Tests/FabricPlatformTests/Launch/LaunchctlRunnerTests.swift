import FabricPlatform
import FabricRuntime
import Foundation
import Network
import Synchronization
import Testing

/// A suite agent job's `launchctl` commands go to the acceptance runner when the launch names its instance's socket
/// (`LaunchctlExecutor`, `LaunchctlRunner`), so the job is not tied to the copy and the copy's quit never makes macOS
/// present its "App Running in Background" notice. The runner here is a listener of the test's own; no test loads,
/// removes or reads a launchd job.
@Suite(.serialized)
struct LaunchctlRunnerTests {
    /// A socket of the run's instance folder (the folder holding the data root's folder) is the runner; a relative
    /// path, one that climbs, one of another instance and the instance folder itself refuse every command; without
    /// the variable the process runs `launchctl` itself.
    @Test func aLaunchNamingItsInstancesSocketAsksTheRunnerAndAnyOtherValueRunsNothing() {
        // Arrange
        let root = URL(filePath: "/private/tmp/fabric-acceptance/90/B2/root", directoryHint: .isDirectory)
        let socket = "/private/tmp/fabric-acceptance/90/launchd/socket"
        let refusedPaths = [
            "fabric-acceptance/90/launchd/socket", "/private/tmp/fabric-acceptance/90/launchd/../launchd/socket",
            "/private/tmp/fabric-acceptance/91/launchd/socket", "/private/tmp/fabric-acceptance/90/B2/root/launchd/socket", "/socket", "",
        ]

        // Act
        let runner = LaunchctlExecutor.suite(forwarded: [LaunchctlExecutor.variable: socket], root: root)
        let direct = LaunchctlExecutor.suite(forwarded: ["FABRIC_DATA_ROOT": root.path(percentEncoded: false)], root: root)
        let refused = refusedPaths.map { LaunchctlExecutor.suite(forwarded: [LaunchctlExecutor.variable: $0], root: root) }
        let instanceRoot = LaunchctlExecutor.suite(
            forwarded: [LaunchctlExecutor.variable: socket], root: URL(filePath: "/private/tmp/fabric-acceptance/90", directoryHint: .isDirectory))

        // Assert
        #expect(runner == .runner(socket: URL(filePath: socket, directoryHint: .notDirectory)))
        #expect(direct == .direct)
        #expect(refused == Array(repeating: .refused, count: refusedPaths.count))
        #expect(instanceRoot == .refused)
        #expect(LaunchctlExecutor.variable == "FABRIC_SUITE_LAUNCHD")
    }

    /// The registration takes its executor from the launch's suite settings, and the job it writes carries the socket,
    /// so the agent's own removal of its job also goes to the runner.
    @Test func theRegistrationAsksTheRunnerAndForwardsItsSocketToTheAgent() {
        // Arrange
        let root = URL(filePath: "/private/tmp/fabric-acceptance/90/B2/root", directoryHint: .isDirectory)
        let launch = [
            "FABRIC_DATA_ROOT": root.path(percentEncoded: false), LaunchctlExecutor.variable: "/private/tmp/fabric-acceptance/90/launchd/socket",
            "HOME": "/Users/someone",
        ]
        let forwarded = LaunchdJobRegistration.forwarded(from: launch)

        // Act
        let registration = LaunchdJobRegistration(label: "app.fabric.acceptance.90.agent", root: root, bundle: .main, forwarded: forwarded)
        let job = LaunchdJobRegistration.job(
            template: ["ProgramArguments": ["Contents/MacOS/Fabric"]], label: registration.label,
            executable: URL(filePath: "/private/tmp/fabric-acceptance/90/apps/x/Fabric.app/Contents/MacOS/Fabric"),
            identifier: "app.fabric.mac.acceptance.90", forwarded: forwarded)

        // Assert
        #expect(registration.executor == .runner(socket: URL(filePath: "/private/tmp/fabric-acceptance/90/launchd/socket", directoryHint: .notDirectory)))
        #expect((job["EnvironmentVariables"] as? [String: String])?[LaunchctlExecutor.variable] == "/private/tmp/fabric-acceptance/90/launchd/socket")
        #expect(forwarded["HOME"] == nil)
    }

    /// Each command reaches the runner as one JSON line with the job's label and file, and the runner's status is the
    /// command's: a listed label is `enabled`, an unlisted one `notRegistered`.
    @Test func eachCommandReachesTheRunnerWithTheJobsLabelAndFileAndTakesItsStatus() async throws {
        // Arrange
        let folder = try ShortFolder()
        let root = folder.url.appending(path: "B2/root", directoryHint: .isDirectory)
        let socket = folder.url.appending(path: "launchd/socket", directoryHint: .notDirectory)
        let runner = try TestRunner(socket: socket) { $0["command"] == "print" ? 113 : 0 }
        let registration = LaunchdJobRegistration(
            label: "app.fabric.acceptance.90.agent", root: root, bundle: .main,
            forwarded: [LaunchctlExecutor.variable: socket.path(percentEncoded: false)])

        // Act
        let unlisted = await registration.status()
        runner.answer { _ in 0 }
        let listed = await registration.status()
        let bootout = LaunchctlRunner.request(.bootout, label: registration.label, plist: registration.plist, socket: socket)
        runner.answer { _ in 3 }
        let bootstrap = LaunchctlRunner.request(.bootstrap, label: registration.label, plist: registration.plist, socket: socket)
        runner.stop()

        // Assert
        #expect(unlisted == .notRegistered)
        #expect(listed == .enabled)
        #expect(bootout == 0)
        #expect(bootstrap == 3)
        let plist = root.appending(path: "app.fabric.acceptance.90.agent.plist").path(percentEncoded: false)
        #expect(
            runner.requests() == ["print", "print", "bootout", "bootstrap"].map {
                ["command": $0, "label": "app.fabric.acceptance.90.agent", "plist": plist]
            })
    }

    /// A runner that is not listening gives no status, and a refused executor runs nothing: the label then counts as
    /// not registered, and this process never runs `launchctl` itself in its place.
    @Test func noRunnerAndARefusedExecutorGiveNoStatus() async throws {
        // Arrange
        let folder = try ShortFolder()
        let missing = folder.url.appending(path: "launchd/socket", directoryHint: .notDirectory)
        let refused = LaunchdJobRegistration(
            label: "app.fabric.acceptance.90.agent", root: URL(filePath: "/private/tmp/fabric-acceptance/90/B2/root", directoryHint: .isDirectory),
            bundle: .main, forwarded: [LaunchctlExecutor.variable: "relative/launchd/socket"])

        // Act
        let unanswered = LaunchctlRunner.request(.print, label: "app.fabric.acceptance.90.agent", plist: missing, socket: missing)
        let status = await refused.status()

        // Assert
        #expect(unanswered == LaunchctlRunner.unanswered)
        #expect(refused.executor == .refused)
        #expect(status == .notRegistered)
    }
}

/// A folder under /private/tmp short enough for a Unix socket's path, removed when the value goes away.
private final class ShortFolder {
    /// The folder.
    let url: URL

    init() throws {
        url = URL(filePath: "/private/tmp/lr-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url.appending(path: "launchd"), withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// The acceptance runner's side for a test: answers each request line with the status `answer` gives it and keeps
/// the requests.
private final class TestRunner: Sendable {
    /// The listener.
    private let listener: NWListener
    /// The requests received, in order.
    private let received = Mutex<[[String: String]]>([])
    /// The status for each request.
    private let answers: Mutex<@Sendable ([String: String]) -> Int>

    init(socket: URL, answer: @escaping @Sendable ([String: String]) -> Int) throws {
        answers = Mutex(answer)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: socket.path(percentEncoded: false))
        listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "app.fabric.test-runner")
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let line = (data ?? Data()).split(separator: UInt8(ascii: "\n")).first ?? Data()
                let request = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: String] ?? [:]
                self.received.withLock { $0.append(request) }
                let status = self.answers.withLock { $0 }(request)
                connection.send(
                    content: Data("{\"status\": \(status)}\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else {
            listener.cancel()
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Answers the following requests with `answer`.
    func answer(_ answer: @escaping @Sendable ([String: String]) -> Int) {
        answers.withLock { $0 = answer }
    }

    /// The requests received so far.
    func requests() -> [[String: String]] {
        received.withLock { $0 }
    }

    /// Stops listening.
    func stop() {
        listener.cancel()
    }
}
