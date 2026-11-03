import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// A host composed in the test process as a member of an in-process rig (`HostPlatform` with the `inProcess` lifeline,
/// CR-W13-102): the production composition of `FabricHost` on a platform whose process identity is the member's own,
/// over an in-process homeserver and a manual clock. Its run returns at its end instead of exiting the process, its
/// role lock excludes another member as it excludes another process, and what it writes names the member's pid and
/// instance, never the test process's.
@Suite(.scratchDirectory)
struct HostMemberTests {
    /// A member answers `ready` and `status` with its own pid; asked to quit, its run returns `quit` with `exited`
    /// written, every task of the host ended, and its `app.lock` free for the next app member of the root.
    @Test func inProcessMemberAnswersAsItsOwnRunAndItsRunReturnsOnceItQuit() async throws {
        // Arrange
        let rig = try MemberRig(named: "member-quit")
        let member = try await rig.start(.app, as: ProcessIdentity(pid: 90_011, instance: .drawn()))
        let run = member.time.activity.root("test.member") { await member.member.run() }

        // Act
        let status = await member.send("status")
        await member.member.quit()
        let ending = await run.value
        await member.time.settle()
        let next = try await rig.start(.app, as: ProcessIdentity(pid: 90_012, instance: .drawn()))
        let nextRun = next.time.activity.root("test.next") { await next.member.run() }
        await next.member.quit()
        let nextEnding = await nextRun.value

        // Assert
        #expect(status[member: "result"][member: "pid"] == 90_011)
        #expect(member.lines.events(named: "ready").map { $0[member: "pid"] } == [90_011])
        #expect(ending == .quit)
        #expect(member.lines.events(named: "exited").map { $0[member: "bounded"] } == [.null])
        #expect(member.time.activity.snapshot?.live == 0)
        #expect(nextEnding == .quit)
        #expect(next.lines.events(named: "ready").map { $0[member: "pid"] } == [90_012])
    }

    /// While one app member holds the root's `app.lock`, a second app member of the same root is refused at once
    /// (`roleLockHeld`, a manual clock retries nothing), as a second app host process is.
    @Test func secondAppMemberOfARootIsRefusedWhileTheFirstHoldsAppLock() async throws {
        // Arrange
        let rig = try MemberRig(named: "member-exclusion")
        let first = try await rig.start(.app, as: ProcessIdentity(pid: 90_021, instance: .drawn()))
        let run = first.time.activity.root("test.first") { await first.member.run() }

        // Act
        let refusal = await #expect(throws: HostStartFailure.self) {
            _ = try await rig.start(.app, as: ProcessIdentity(pid: 90_022, instance: .drawn()))
        }
        await first.member.quit()
        _ = await run.value

        // Assert
        guard case .roleLockHeld = refusal else {
            Issue.record("expected roleLockHeld, got \(String(describing: refusal))")
            return
        }
    }

    /// A member that owns a provisioned account holds its store's `owner.lock` under its own pid and instance: another
    /// acquisition is refused with the member's holder record, which is what an escalating app probes.
    @Test func memberOwningAProvisionedAccountHoldsItsLockAsItsOwnRun() async throws {
        // Arrange
        let rig = try MemberRig(named: "member-owner")
        let identity = ProcessIdentity(pid: 90_031, instance: .drawn())
        let member = try await rig.start(.app, as: identity)
        let run = member.time.activity.root("test.owner") { await member.member.run() }
        let provisioned = await member.send(
            "provision", ["user": "@alice:fabric.test", "device": "ALICEDEV", "accessToken": "token-a", "homeserver": .string(MemberRig.homeserver)])
        guard case .string(let key) = provisioned[member: "result"][member: "account"] else {
            Issue.record("provision refused: \(provisioned)")
            return
        }
        _ = await member.send("settle")
        let store = StoreLocation(root: member.member.environment.paths, account: try AccountKey(key))

        // Act
        let refusal = await #expect(throws: OwnershipFailure.self) {
            _ = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        }
        await member.member.quit()
        _ = await run.value

        // Assert
        guard case .heldBy(.recorded(let holder)) = refusal else {
            Issue.record("expected a recorded holder, got \(String(describing: refusal))")
            return
        }
        #expect(holder.pid == identity.pid)
        #expect(holder.instance == identity.instance)
    }
}

/// Members of one root composed in the test process, each on an in-process platform of its own identity, every request
/// reaching one in-process homeserver.
private struct MemberRig {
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
private struct StartedMember {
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
