@testable import FabricAgentAccess
import FabricCore
import FabricStore
import FabricWork
import Synchronization
import Testing

/// Where `ProcessOperationsSource` reads a command's kind, origin and payload (agent access 6.3, `CommandNaming`): the
/// importer commits the store before it deletes the inbox row, so an import that runs right after the first read never
/// hides the command from both reads, and a command already imported or never submitted reads as the store says.
struct CommandNamingTests {
    /// The command as both sides name it.
    private static let command = NamedCommand(
        kind: CommandKindID("sync.sendRoomEvent"),
        origin: .agentAccess(
            AgentAccessOrigin(client: try! ClientKey(bytes: Array(repeating: 3, count: 16)), tool: try! CommandTag("send_message"), arguments: try! ArgumentDigest(bytes: Array(repeating: 2, count: 32)))),
        payload: nil)

    /// Each moment the import can run relative to the two reads, and what the lookup must find.
    @Test(arguments: ImportMoment.allCases)
    func commandIsNamedWheneverTheImportRuns(moment: ImportMoment) async throws {
        // Arrange
        let account = ImportingAccount(command: Self.command, moment: moment)

        // Act
        let named = try await CommandNaming.direct.named(
            inbox: { () async throws(StoreFailure) -> NamedCommand? in account.readInbox() },
            store: { () async throws(StoreFailure) -> NamedCommand? in account.readStore() })

        // Assert
        #expect(named == moment.expected(Self.command))
    }
}

/// When the owner imports the command, relative to the lookup's reads.
enum ImportMoment: CaseIterable, Sendable, CustomTestStringConvertible {
    /// Before either read: only the store names it.
    case beforeTheReads
    /// Right after the first read, whichever side that is: the inbox row goes and the store row comes in between.
    case afterTheFirstRead
    /// Never: the submission has not reached the inbox, so nothing names it.
    case neverSubmitted

    /// What the lookup must find for `command`.
    func expected(_ command: NamedCommand) -> NamedCommand? {
        switch self {
        case .beforeTheReads, .afterTheFirstRead: command
        case .neverSubmitted: nil
        }
    }

    /// The name shown in the test report.
    var testDescription: String {
        switch self {
        case .beforeTheReads: "imported before the reads"
        case .afterTheFirstRead: "imported right after the first read"
        case .neverSubmitted: "never submitted"
        }
    }
}

/// One account's inbox and store around one command, importing it at `moment`: the store row is committed, then the
/// inbox row deleted, as `CommandImporter` does.
private final class ImportingAccount: Sendable {
    /// The command.
    private let command: NamedCommand
    /// When the import runs.
    private let moment: ImportMoment
    /// Where the command is and how many reads ran.
    private let state: Mutex<AccountSides>

    /// The account before anything was read.
    init(command: NamedCommand, moment: ImportMoment) {
        self.command = command
        self.moment = moment
        let side: CommandSide =
            switch moment {
            case .beforeTheReads: .store
            case .afterTheFirstRead: .inbox
            case .neverSubmitted: .nowhere
            }
        state = Mutex(AccountSides(side: side, reads: 0))
    }

    /// The inbox's naming of the command.
    func readInbox() -> NamedCommand? {
        read(.inbox)
    }

    /// The store's naming of the command.
    func readStore() -> NamedCommand? {
        read(.store)
    }

    /// Reads `side`, then imports when the moment is after the first read.
    private func read(_ side: CommandSide) -> NamedCommand? {
        let command = command
        let moment = moment
        return state.withLock { state in
            let found = state.side == side ? command : nil
            state.reads += 1
            if case .afterTheFirstRead = moment, state.reads == 1 {
                state.side = .store
            }
            return found
        }
    }
}

/// Where the command is now, and how many reads ran.
private struct AccountSides: Sendable {
    /// Where the command is.
    var side: CommandSide
    /// The reads so far.
    var reads: Int
}

/// Which side names the command.
private enum CommandSide: Sendable, Equatable {
    /// Its inbox row.
    case inbox
    /// The store's intent and kept payload.
    case store
    /// Neither.
    case nowhere
}
