import FabricCore
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The echo of a send never waits for a commit or a flush (DC 12.8, backbone 4.2; attack R1-P7): it is rendered from
/// the in-memory submission before the power-safe inbox commit starts. The mechanism is tested directly, in place of
/// the deleted budget that timed the echo under a 300-room catch-up: the inbox commit is held on a gate no clock opens,
/// and the harness's files are in a test-VFS world whose sync ledger shows what reached the disk.
@Suite(.scratchDirectory)
struct SendEchoMechanismTests {
    /// Ten sends are submitted while the inbox commit of each is held: the outgoing repository shows the ten echoes, in
    /// the order they were made, from this process's submissions, and not one file of the store or the inbox was
    /// synced before them. Once the gate opens (the ten commits then race, so their order is the inbox's), the ledger saw
    /// one full log sync for each of the ten power-safe inbox commits, so it does see the syncs it found none of before
    /// the echoes; the inbox holds the ten commands, and after the owner's import the store shows each send exactly once,
    /// as its outgoing row.
    @Test func tenSendsShowTheirEchoesWhileTheirInboxCommitIsHeldAndNothingIsSyncedFirst() async throws {
        // Arrange
        let harness = try await SendHarness.make(storage: .observed)
        let world = try harness.observedWorld()
        let gate = ClockFreeLatch()
        let submitter = SendSubmitter(submitter: HeldCommandSubmitter(harness.submitter, at: gate), submissions: harness.submissions)
        let sends = try (1...10).map { try SendHarness.text("echo \($0)") }
        let before = world.ledger

        // Act
        var receipts: [Task<CommandReceipt, any Error>] = []
        for (index, send) in sends.enumerated() {
            receipts.append(Task { try await submitter.submit(send, origin: .ui) })
            await gate.untilHeld(atLeast: index + 1)
        }
        let echoes = try await harness.repository.items(in: SendHarness.room)
        let syncedBeforeEchoes = world.ledger.since(before).syncs.count
        gate.open()
        for receipt in receipts {
            _ = try await receipt.value
        }
        let committed = world.ledger.since(before)
        let recorded = try await harness.inbox.entries(limit: sends.count + 1)
        _ = try await harness.importer.importPending()
        let stored = try await harness.repository.items(in: SendHarness.room)

        // Assert
        #expect(echoes.map(\.transaction) == sends.map(\.transaction))
        #expect(echoes.allSatisfy { $0.source == .submitted })
        #expect(syncedBeforeEchoes == 0)
        #expect(recorded.count == sends.count)
        #expect(stored.count == sends.count)
        #expect(Set(stored.map(\.transaction)) == Set(sends.map(\.transaction)))
        #expect(stored.allSatisfy { $0.source == .store })
        #expect(committed.syncs(of: .wal, strength: .full) == sends.count)
    }
}

/// A command submitter that holds every submission at `gate` before the real submitter starts its inbox commit, so
/// a test sees what the user sees while no commit has begun.
struct HeldCommandSubmitter: CommandSubmitter {
    /// The real submitter.
    private let inner: any CommandSubmitter
    /// Where submissions wait.
    private let gate: ClockFreeLatch

    /// `inner`'s submissions, each held at `gate` first.
    init(_ inner: any CommandSubmitter, at gate: ClockFreeLatch) {
        self.inner = inner
        self.gate = gate
    }

    /// Waits at the gate, then records the command through the real submitter.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        await gate.pass()
        return try await inner.submit(command)
    }
}
