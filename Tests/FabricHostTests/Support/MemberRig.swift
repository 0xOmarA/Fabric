import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// Members of one root composed in the test process, each on an in-process platform of its own identity, every request
/// reaching one in-process homeserver over a `MemoryTransport` of the member's own. Each member's `settle` and
/// `advanceClock` lines and its settle after it quit hold the rest rule (`HostRestRule`, CR-W13-168).
struct MemberRig {
    /// The host name of the homeserver: `--homeserver` points every account here.
    static let homeserver = "https://hs.fabric.test"

    /// The root every member shares.
    let root: URL
    /// The homeserver.
    let server = MemoryHomeserver(time: ManualTimeSource())

    /// A rig on a scratch folder named `name`.
    init(named name: String) throws {
        root = try TestScratch.newFolder(named: name)
    }

    /// Starts a member in `role` as `identity`, on a manual clock with relayed signals and a fixed boot session, with
    /// `options` added to its command line and its agent-access server listening as `accessListening` says. Its
    /// coordinator sends through what `handOff` makes of its wire to the homeserver (the wire itself unless a test of the
    /// rest rule puts a gate between them, `HandOffGate`), and a breach of the rule is reported as `reporting` says.
    func start(
        _ role: HostRole, as identity: ProcessIdentity, options extra: [String] = [], accessListening: HostAccessListening = .loopback,
        reporting: RestBreachReporting = .issue, handOff: @escaping @Sendable (any HTTPTransport) -> any HTTPTransport = { $0 }
    ) async throws(HostStartFailure) -> StartedMember {
        let arguments =
            [
                "--root", root.path(percentEncoded: false), "--homeserver", Self.homeserver, "--host-role", role.name, "--clock", "manual",
                "--signals", "relay", "--boot-session", "0123456789abcdef0123456789abcdef",
            ] + extra
        let options: HostOptions
        do {
            options = try HostOptions.parse(arguments)
        } catch {
            throw .root(String(describing: error))
        }
        let lines = CapturedLines()
        let output = HostOutput(sink: lines)
        let platform = HostPlatform(
            process: identity,
            signals: HostSignals(root: options.paths, process: identity, yieldRequests: options.yieldRequests, channel: options.signals.channel(output: output)),
            probe: NoHolderProbe(), lifeline: .inProcess, accessListening: accessListening)
        let transport = MemoryTransport(servers: ["hs.fabric.test": server])
        let member = try await HostMember.start(options, platform: platform, output: output, wire: { _ in handOff(transport) })
        guard case .manual(let time, _) = member.environment.time else {
            throw .root("the member runs on the system clocks")
        }
        return StartedMember(
            member: member, lines: lines, time: time,
            rule: HostRestRule(onTheWire: member.environment.exchanges, wire: transport, reporting: reporting))
    }
}

/// A started member, the lines it wrote and its manual clocks.
struct StartedMember {
    /// The member.
    let member: HostMember
    /// The lines it wrote.
    let lines: CapturedLines
    /// Its clocks.
    let time: ManualTimeSource
    /// The rest rule over its exchanges and its wire.
    let rule: HostRestRule

    /// Sends the control line `command` with `arguments` straight to the member's controller and returns its answer; a
    /// `settle` or `advanceClock` line that answered `ok` left the member at rest, which the rest rule then checks (a
    /// breach is an issue at `sourceLocation`).
    func send(_ command: String, _ arguments: JSONValue = [:], sourceLocation: SourceLocation = #_sourceLocation) async -> JSONValue {
        let id = lines.nextID()
        let line: JSONValue = ["id": .number(JSONNumber(id)), "cmd": .string(command), "args": arguments]
        await member.controller.handle(line: String(decoding: line.encoded(), as: UTF8.self))
        let answer = lines.answer(to: id)
        rule.enforce(after: command, answered: answer, sourceLocation: sourceLocation)
        return answer
    }

    /// Settles the member's clocks once it quit and its run ended, and holds the rest rule there.
    func settleAfterQuit(sourceLocation: SourceLocation = #_sourceLocation) async {
        await time.settle()
        rule.enforce(at: "the member's quit", sourceLocation: sourceLocation)
    }
}
