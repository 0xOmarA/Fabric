import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// One test host composed in the test process from its command line (`HostEnvironment.build`, PN 4.4), its requests
/// going to an in-process homeserver over `MemoryTransport` instead of the system's URL loading, and its answers and
/// events captured instead of written to standard output. Everything else is the host's production composition.
///
/// ```swift
/// let host = try await ComposedHost.build(named: "settle", ["--host-role", "app", "--clock", "manual"])
/// let running = try await host.running()
/// let answer = await running.send("settle", ["untilExchanges": 1])
/// ```
struct ComposedHost {
    /// The environment, built from the command line.
    let environment: HostEnvironment
    /// The homeserver every request reaches.
    let server: MemoryHomeserver
    /// The lines the host wrote.
    let lines: CapturedLines

    /// The host name of the homeserver: `--homeserver` points every account here.
    static let homeserver = "https://hs.fabric.test"

    /// A host of `arguments` (besides `--root` and `--homeserver`) on a scratch folder named `name`.
    static func build(named name: String, _ arguments: [String]) async throws -> ComposedHost {
        let root = try TestScratch.newFolder(named: name)
        let options = try HostOptions.parse(["--root", root.path(percentEncoded: false), "--homeserver", homeserver] + arguments)
        let server = MemoryHomeserver(time: ManualTimeSource())
        let lines = CapturedLines()
        let output = HostOutput(sink: lines)
        let platform = HostPlatform(
            process: .current,
            signals: HostSignals(root: options.paths, process: .current, yieldRequests: options.yieldRequests, channel: options.signals.channel(output: output)),
            probe: options.role.holderProbe(output: output), lifeline: .inProcess)
        let environment = try await HostEnvironment.build(
            options, platform: platform, output: output, wire: { _ in MemoryTransport(servers: ["hs.fabric.test": server]) })
        return ComposedHost(environment: environment, server: server, lines: lines)
    }

    /// The host's manual clocks; fails the test on the system clocks.
    var manual: ManualTimeSource {
        get throws {
            guard case .manual(let manual, _) = environment.time else {
                throw ComposedHostFailure.systemClocks
            }
            return manual
        }
    }

    /// The production runtime and control lines over the environment, with the runtime running as a tracked task of the
    /// host's activity, as `HostProcess` runs it.
    func running() async throws -> RunningHost {
        let runtime = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let controller = await self.controller(runtime: runtime, access: access, demand: HostDemand())
        let task = environment.time.source.activity.root("test.host.runtime") { await runtime.run() }
        return RunningHost(controller: controller, runtime: runtime, task: task, lines: lines, time: environment.time)
    }
}

extension ComposedHost {
    /// The host's control lines over `runtime` and `access`, with `demand` as the demand its agent-access server
    /// publishes and `serving` the handle the server is attached to, as `HostMember` composes them.
    func controller(runtime: ProcessRuntime, access: ProcessAccess, demand: HostDemand, serving: HostAccessServing = HostAccessServing()) async -> HostController {
        let surface = await HostSurface(
            routing: .ui(HostNavigation(output: HostOutput(sink: lines))), accounts: access, role: environment.options.role,
            idle: environment.idle, time: environment.time.source, output: HostOutput(sink: lines))
        return HostController(
            environment: environment, runtime: runtime, access: access, output: HostOutput(sink: lines), surface: surface,
            quit: { await runtime.quit(.terminating) }, start: {}, demand: demand, standing: nil, serving: serving)
    }
}

/// A composed host whose runtime runs, driven by control lines as the harness drives a host process.
struct RunningHost {
    /// The host's control lines.
    let controller: HostController
    /// The runtime.
    let runtime: ProcessRuntime
    /// The runtime's run.
    let task: Task<Void, Never>
    /// The lines the host wrote.
    let lines: CapturedLines
    /// The host's clocks.
    let time: HostTime

    /// Sends the control line `command` with `arguments` and returns its answer line.
    func send(_ command: String, _ arguments: JSONValue = [:]) async -> JSONValue {
        let id = lines.nextID()
        let line: JSONValue = ["id": .number(JSONNumber(id)), "cmd": .string(command), "args": arguments]
        await controller.handle(line: String(decoding: line.encoded(), as: UTF8.self))
        return lines.answer(to: id)
    }

    /// Quits the runtime and waits for its run to end and, on a manual clock, for its tasks to settle.
    func quit() async {
        await runtime.quit(.terminating)
        await task.value
        if case .manual(let manual, _) = time {
            await manual.settle()
        }
    }
}

/// Every line a composed host wrote, in order.
final class CapturedLines: OutputSink {
    /// The lines and the last command id handed out.
    private let state = Mutex(CapturedState())

    /// No lines yet.
    init() {}

    /// Keeps `line`.
    func write(line: JSONValue) {
        state.withLock { $0.lines.append(line) }
    }

    /// A command id no line used before.
    func nextID() -> Int64 {
        state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
    }

    /// The answer line of command `id`, `.null` when there is none.
    func answer(to id: Int64) -> JSONValue {
        state.withLock { $0.lines }.last { line in
            guard case .object(let members) = line else {
                return false
            }
            return members["id"] == .number(JSONNumber(id))
        } ?? .null
    }

    /// The `data` of every event named `name`, oldest first.
    func events(named name: String) -> [JSONValue] {
        state.withLock { $0.lines }.compactMap { line in
            guard case .object(let members) = line, members["event"] == .string(name) else {
                return nil
            }
            return members["data"]
        }
    }
}

/// What a `CapturedLines` holds.
private struct CapturedState {
    /// The lines.
    var lines: [JSONValue] = []
    /// The last command id.
    var lastID: Int64 = 0
}

/// Why a composed host cannot give the test what it asked for.
enum ComposedHostFailure: Error {
    /// The host runs on the system clocks.
    case systemClocks
    /// A control line was refused: its answer.
    case refused(JSONValue)
}

extension JSONValue {
    /// The member `key` of an object, `.null` for anything else or a missing member.
    subscript(member key: JSONKey) -> JSONValue {
        guard case .object(let members) = self else {
            return .null
        }
        return members[key] ?? .null
    }
}
