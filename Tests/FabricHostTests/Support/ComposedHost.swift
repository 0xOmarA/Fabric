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
import Testing

/// One test host composed in the test process from its command line (`HostEnvironment.build`, PN 4.4), its requests
/// going to an in-process homeserver over `MemoryTransport` instead of the system's URL loading, and its answers and
/// events captured instead of written to standard output. Everything else is the host's production composition.
///
/// Every rest it reaches for a test holds the rest rule (`HostRestRule`, CR-W13-168): a `settle` or `advanceClock`
/// line's `ok` answer (`RunningHost.send`, and the lines of the worlds built on it), a settle or advance through
/// `quiescence`, and the settle after the runtime quit (`RunningHost.quit()`, `settleAfterQuit`) each find the host's
/// exchanges on the wire equal to the requests the homeserver holds of its wire, or fail.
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
    /// The rest rule over the host's exchanges and its wire to the homeserver.
    let rule: HostRestRule

    /// The host name of the homeserver: `--homeserver` points every account here.
    static let homeserver = "https://hs.fabric.test"

    /// A host of `arguments` (besides `--root` and `--homeserver`) on a scratch folder named `name`. Its coordinator
    /// sends through what `handOff` makes of its wire to the homeserver: the wire itself unless a test of the rest rule
    /// puts a gate between them (`HandOffGate`); the rule counts the wire's own held requests either way, and reports a
    /// breach as `reporting` says.
    static func build(
        named name: String, _ arguments: [String], reporting: RestBreachReporting = .issue,
        handOff: @escaping @Sendable (any HTTPTransport) -> any HTTPTransport = { $0 }
    ) async throws -> ComposedHost {
        let root = try TestScratch.newFolder(named: name)
        let options = try HostOptions.parse(["--root", root.path(percentEncoded: false), "--homeserver", homeserver] + arguments)
        let server = MemoryHomeserver(time: ManualTimeSource())
        let transport = MemoryTransport(servers: ["hs.fabric.test": server])
        let lines = CapturedLines()
        let output = HostOutput(sink: lines)
        let platform = HostPlatform(
            process: .current,
            signals: HostSignals(root: options.paths, process: .current, yieldRequests: options.yieldRequests, channel: options.signals.channel(output: output)),
            probe: options.role.holderProbe(output: output), lifeline: .inProcess)
        let environment = try await HostEnvironment.build(options, platform: platform, output: output, wire: { _ in handOff(transport) })
        return ComposedHost(
            environment: environment, server: server, lines: lines,
            rule: HostRestRule(onTheWire: environment.exchanges, wire: transport, reporting: reporting))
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

    /// The host's settle and advance (`HostQuiescence`, as its `settle` and `advanceClock` lines run them), each held to
    /// the rest rule once it returned; fails the test on the system clocks.
    var quiescence: ComposedQuiescence {
        get throws {
            guard let quiescence = environment.quiescence else {
                throw ComposedHostFailure.systemClocks
            }
            return ComposedQuiescence(quiescence: quiescence, rule: rule)
        }
    }

    /// Settles the host's manual clocks once its runtime quit and its run ended, as a test's end does, and holds the
    /// rest rule there ("the settle after the quit"): every exchange the quit left on the wire is a request the server
    /// still holds. Nothing on the system clocks.
    func settleAfterQuit(sourceLocation: SourceLocation = #_sourceLocation) async {
        guard case .manual(let manual, _) = environment.time else {
            return
        }
        await manual.settle()
        rule.enforce(at: "the settle after the quit", sourceLocation: sourceLocation)
    }

    /// The production runtime and control lines over the environment, with the runtime running as a tracked task of the
    /// host's activity, as `HostProcess` runs it.
    func running() async throws -> RunningHost {
        let runtime = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let controller = await self.controller(runtime: runtime, access: access, demand: HostDemand())
        let task = environment.time.source.activity.root("test.host.runtime") { await runtime.run() }
        return RunningHost(controller: controller, runtime: runtime, task: task, lines: lines, time: environment.time, rule: rule)
    }
}

/// A composed host's settle and advance, as its `settle` and `advanceClock` lines run them, held to the rest rule
/// (`HostRestRule`) each time one returned.
struct ComposedQuiescence: Sendable {
    /// The host's own settle and advance.
    private let quiescence: HostQuiescence
    /// The rest rule over the host's exchanges and its wire.
    private let rule: HostRestRule

    /// The settle and advance of `quiescence`, checked by `rule`.
    init(quiescence: HostQuiescence, rule: HostRestRule) {
        self.quiescence = quiescence
        self.rule = rule
    }

    /// Returns once the host is quiescent (with `target` exchanges on the wire when given) and the rest rule holds;
    /// throws `ComposedHostFailure.control` when the settle fails, `.exchangesUnmatched` when the rule does.
    func settle(untilExchanges target: Int?) async throws(ComposedHostFailure) {
        do throws(ControlFailure) {
            try await quiescence.settle(untilExchanges: target)
        } catch {
            throw .control(error)
        }
        try rule.check()
    }

    /// Moves the host's clocks by `duration` (`asleep`: the continuous clock only) and returns once the host settled and
    /// the rest rule holds; throws as `settle(untilExchanges:)` does.
    func advance(by duration: Duration, asleep: Bool) async throws(ComposedHostFailure) {
        do throws(ControlFailure) {
            try await quiescence.advance(by: duration, asleep: asleep)
        } catch {
            throw .control(error)
        }
        try rule.check()
    }

    /// The host's clocks, census and running tasks now, as the `settle` line answers them.
    var reading: JSONValue {
        quiescence.reading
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
    /// The rest rule over the host's exchanges and its wire.
    let rule: HostRestRule

    /// Sends the control line `command` with `arguments` and returns its answer line; a `settle` or `advanceClock` line
    /// that answered `ok` left the host at rest, which the rest rule then checks (a breach is an issue at
    /// `sourceLocation`).
    func send(_ command: String, _ arguments: JSONValue = [:], sourceLocation: SourceLocation = #_sourceLocation) async -> JSONValue {
        let id = lines.nextID()
        let line: JSONValue = ["id": .number(JSONNumber(id)), "cmd": .string(command), "args": arguments]
        await controller.handle(line: String(decoding: line.encoded(), as: UTF8.self))
        let answer = lines.answer(to: id)
        rule.enforce(after: command, answered: answer, sourceLocation: sourceLocation)
        return answer
    }

    /// Quits the runtime and waits for its run to end and, on a manual clock, for its tasks to settle, where the rest
    /// rule holds too.
    func quit(sourceLocation: SourceLocation = #_sourceLocation) async {
        await runtime.quit(.terminating)
        await task.value
        if case .manual(let manual, _) = time {
            await manual.settle()
            rule.enforce(at: "the runtime's quit", sourceLocation: sourceLocation)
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
enum ComposedHostFailure: Error, Equatable {
    /// The host runs on the system clocks.
    case systemClocks
    /// A control line was refused: its answer.
    case refused(JSONValue)
    /// The host's settle or advance failed.
    case control(ControlFailure)
    /// The host came to rest with these exchanges on the wire and a different number of its requests held by the
    /// server (the rest rule, CR-W13-168).
    case exchangesUnmatched(HostExchanges)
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
