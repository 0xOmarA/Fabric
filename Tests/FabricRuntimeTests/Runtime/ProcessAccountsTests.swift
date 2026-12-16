import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// A process's access to an account it does not own (backbone 3.4; PN 1.8.7; EI 1.7): the inbox and readers a
/// notification response goes through, in a process whose ownership loop never ran a custody check.
@Suite(.scratchDirectory)
struct ProcessAccountsTests {
    /// The agent stands by while the app owns the account, so its ownership loop never checked custody and holds no
    /// sealing key. A notification response's command submitted there is still sealed into the account's inbox and
    /// wakes the owner: the submitter runs the custody check that publishes the key (PN-S57).
    @Test
    func aStandingByAgentsResponseCommandIsSealedIntoTheInboxAndWakesTheOwner() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let agent = unit.otherProcess(role: .agent)
        let coordinator = try OwnershipCoordinator(environment: agent, conditions: ProcessConditions(), crashLoop: .notTracked)
        let accounts = ProcessAccounts(environment: agent, coordinator: coordinator)
        let command = Command(
            id: CommandID.random(), kind: CommandKindID("test.response"), payloadVersion: try PayloadVersion(1), lane: .independent,
            origin: .ui, payload: .object(JSONObject(members: [])), trace: TraceID.random())

        // Act
        let lookup = await accounts.submitter(for: account.key)
        let receipt: CommandReceipt? =
            switch lookup {
            case .submitter(let submitter): try? await submitter.submit(command)
            case .unavailable: nil
            }

        // Assert
        #expect(receipt?.id == command.id)
        #expect(unit.platform.posted.contains(.commandsSubmitted(account.key)))
    }
}
