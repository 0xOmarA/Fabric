import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestServer
import FabricTestTime
import Foundation

/// Members of one root composed in the test process, each on an in-process platform of its own identity, every request
/// reaching one in-process homeserver.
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

    /// Starts a member in `role` as `identity`, on a manual clock with relayed signals and a fixed boot session.
    func start(_ role: HostRole, as identity: ProcessIdentity) async throws(HostStartFailure) -> StartedMember {
        let arguments = [
            "--root", root.path(percentEncoded: false), "--homeserver", Self.homeserver, "--host-role", role.name, "--clock", "manual",
            "--signals", "relay", "--boot-session", "0123456789abcdef0123456789abcdef",
        ]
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
            probe: NoHolderProbe(), lifeline: .inProcess)
        let server = server
        let member = try await HostMember.start(
            options, platform: platform, output: output, wire: { _ in MemoryTransport(servers: ["hs.fabric.test": server]) })
        guard case .manual(let time, _) = member.environment.time else {
            throw .root("the member runs on the system clocks")
        }
        return StartedMember(member: member, lines: lines, time: time)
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

    /// Sends the control line `command` with `arguments` straight to the member's controller and returns its answer.
    func send(_ command: String, _ arguments: JSONValue = [:]) async -> JSONValue {
        let id = lines.nextID()
        let line: JSONValue = ["id": .number(JSONNumber(id)), "cmd": .string(command), "args": arguments]
        await member.controller.handle(line: String(decoding: line.encoded(), as: UTF8.self))
        return lines.answer(to: id)
    }
}
