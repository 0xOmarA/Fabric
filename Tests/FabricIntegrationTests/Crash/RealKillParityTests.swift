import Darwin
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The one real `SIGKILL` of each store kind that has none elsewhere (docs/TESTING.md rule 5, ES 1.13.5, DC 20.3): the
/// inbox, `registry.sqlite` and `agent.sqlite`. Every other crash test of these stores halts a crash world in process;
/// these check that the in-process halt means what a kill means.
///
/// Each runs one clock-free workload twice from the same seed: in a child process killed with `SIGKILL` at the
/// workload's last `shared.<kind>.beforeCommit`, and in a crash world halted at that boundary. The two stores must hold
/// equal logical digests (every table's rows, `PRAGMA integrity_check`), and the killed one must be what its successor
/// expects. The account store's real kill is the system suite's (a host killed during a handover); `ui.sqlite` has none
/// (its torn-file cover is the power-loss matrix).
@Suite(.scratchDirectory)
struct RealKillParityTests {
    /// BB-A11 at the inbox: the app is killed while its fourth send's inbox commit is in flight. The killed inbox and
    /// the halted one hold the same rows: the first three commands, decoded alike; the fourth left nothing. The owner
    /// then imports the three and delivers each once, in submission order, with the transaction ID the app gave it, and
    /// the inbox is empty.
    @Test func inboxRealKillMatchesTheInProcessHalt() async throws {
        // Arrange
        let parity = try await ParityRun.prepare(.inbox)
        let child = try ParityChild.start(parity)
        let server = ParityServer()
        let time = ManualTimeSource()
        let sends = try ParityAccount.sends()

        // Act
        let halted = try await parity.haltInProcess()
        let report = await child.report()
        _ = Darwin.kill(child.processIdentifier, SIGKILL)
        let ending = await child.ending()
        let killedDigest = try parity.digest(of: parity.childRoot)
        let haltedDigest = try parity.digest(of: parity.haltRoot)
        let killedEntries = try await ParityInbox.entries(parity.childRoot)
        let haltedEntries = try await ParityInbox.entries(parity.haltRoot)
        let succession = try await ParityInbox.importAndDeliver(parity.childRoot, server: server, time: time)

        // Assert
        #expect(report == .halted(parity.boundary))
        #expect(ending == .killed)
        #expect(halted == ParityHalt(killedAt: .killed(parity.boundary), faults: []))
        #expect(killedDigest == haltedDigest)
        #expect(killedDigest.integrity == ["ok"])
        #expect(killedDigest.rowCount(of: "command") == 3)
        #expect(killedEntries == haltedEntries)
        #expect(killedEntries.map(\.parityCommandID) == sends.prefix(3).map(\.id))
        #expect(succession.report.imported == sends.prefix(3).map(\.id))
        #expect(succession.quiescence == .waiting)
        #expect(succession.inboxAfterImport.isEmpty)
        #expect(
            await server.delivered
                == zip(try ["parity-txn-1", "parity-txn-2", "parity-txn-3"].map(TransactionId.init), ParityAccount.bodies)
                .map { ParityDelivery(txnId: $0, body: $1) })
        #expect(await server.requests == 3)
        #expect(time.sleeperCount == 0)
    }

    /// The creation journal (EI 1.8): the app is killed while account A's last creation step (`creatingStore` to
    /// `active`) is in flight, after it registered account B. The killed registry and the halted one hold the same
    /// rows: A at `creatingStore`, B at `creatingKey`. The next app resumes A's creation from the surviving sequence.
    @Test func registryRealKillMatchesTheInProcessHalt() async throws {
        // Arrange
        let parity = try await ParityRun.prepare(.registry)
        let child = try ParityChild.start(parity)
        let first = try ParityAccount.key()

        // Act
        let halted = try await parity.haltInProcess()
        let report = await child.report()
        _ = Darwin.kill(child.processIdentifier, SIGKILL)
        let ending = await child.ending()
        let killedDigest = try parity.digest(of: parity.childRoot)
        let haltedDigest = try parity.digest(of: parity.haltRoot)
        let registry = try await AccountRegistry.open(
            FabricPaths(root: parity.childRoot), writer: .app, profile: .app, signals: LocalOnlySignals())
        let survivors = try await registry.accounts()
        let interrupted = try #require(survivors.first { $0.key == first })
        let resumed = try await registry.transition(first, from: interrupted.sequence, to: .active)

        // Assert
        #expect(report == .halted(parity.boundary))
        #expect(ending == .killed)
        #expect(halted == ParityHalt(killedAt: .killed(parity.boundary), faults: []))
        #expect(killedDigest == haltedDigest)
        #expect(killedDigest.integrity == ["ok"])
        #expect(killedDigest.rowCount(of: "account") == 2)
        #expect(survivors.map(\.stage) == [.creating(.creatingStore), .creating(.creatingKey)])
        guard case .applied(let row) = resumed else {
            Issue.record("the resumed creation lost its compare-and-set: \(resumed)")
            return
        }
        #expect(row.stage == .active)
        #expect(row.sequence.value == interrupted.sequence.value + 1)
    }

    /// PN 1.10.2's crash-loop count in `agent.sqlite`: the agent is killed while its third ownership start at one
    /// position and build is in flight. The killed file and the halted one hold the same rows: two starts and one yield
    /// liveness bump. The next agent opens the file as it was (not recreated), reads two starts and counts the next as
    /// the third.
    @Test func agentStatusRealKillMatchesTheInProcessHalt() async throws {
        // Arrange
        let parity = try await ParityRun.prepare(.agentStatus)
        let child = try ParityChild.start(parity)
        let account = try ParityAccount.key()

        // Act
        let halted = try await parity.haltInProcess()
        let report = await child.report()
        _ = Darwin.kill(child.processIdentifier, SIGKILL)
        let ending = await child.ending()
        let killedDigest = try parity.digest(of: parity.childRoot)
        let haltedDigest = try parity.digest(of: parity.haltRoot)
        let successor = try await AgentStatusStore.open(FabricPaths(root: parity.childRoot), profile: .agent)
        let record = try await successor.catchUpRecord(of: account)
        let liveness = try await successor.yieldLivenessCounter(of: account)
        let nextStart = try await successor.recordOwnershipStart(
            account, position: try ParityAccount.position(), build: ParityAccount.build)

        // Assert
        #expect(report == .halted(parity.boundary))
        #expect(ending == .killed)
        #expect(halted == ParityHalt(killedAt: .killed(parity.boundary), faults: []))
        #expect(killedDigest == haltedDigest)
        #expect(killedDigest.integrity == ["ok"])
        #expect(successor.opening == .opened)
        guard case .counting(let count) = record else {
            Issue.record("no crash-loop count survived: \(record)")
            return
        }
        #expect(count.starts == 2)
        #expect(count.position == (try ParityAccount.position()).bytes)
        #expect(count.build == ParityAccount.build)
        #expect(liveness == 1)
        #expect(nextStart == 3)
    }
}
