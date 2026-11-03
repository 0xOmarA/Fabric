package import FabricCore
package import FabricMCP
package import FabricSync

/// Handed to query bodies (agent access 5.4). Every member reads; nothing here submits a command another person could
/// see. The framework builds it after the dispatcher's checks, so a body sees only the account and rooms those checks
/// resolved.
package struct QueryContext: Sendable {
    /// The approved client making the call.
    package let client: ApprovedClient
    /// The grant of the account the dispatcher resolved, when the tool names one or the client has one account.
    private let resolved: AccountReads?
    /// Every granted account the call covers.
    package let accounts: [AccountReads]
    /// The rooms the room gates resolved and checked, by the name of the argument that named them.
    private let gatedRooms: [FieldName: GatedRoom]
    /// Characters left in this result (5.10).
    package let budget: ResultBudget
    /// Progress for the call; does nothing when the client sent no progress token.
    package let progress: CallProgress

    /// A context; only the dispatcher builds one.
    init(
        client: ApprovedClient, resolved: AccountReads?, accounts: [AccountReads], gatedRooms: [FieldName: GatedRoom],
        budget: ResultBudget, progress: CallProgress
    ) {
        self.client = client
        self.resolved = resolved
        self.accounts = accounts
        self.gatedRooms = gatedRooms
        self.budget = budget
        self.progress = progress
    }

    /// The account the framework resolved from the input's account field, or the only granted account; a tool with no
    /// account field and several accounts asking for one is an `internal_fault`, since it should read `accounts`.
    package func account() throws(ToolError) -> AccountReads {
        guard let resolved else {
            throw .internalFault(FaultReference.logged("a body asked for the account of a call that resolved none"))
        }
        return resolved
    }

    /// The conversation a room gate names, exactly as dispatch resolved and checked it, with the capabilities it read.
    /// A body uses this for a gated argument, never a second resolution, so it cannot act on another room than the
    /// gate checked; asking for an argument no room gate named is an `internal_fault`.
    package func gatedRoom<Input: ToolInput>(_ argument: any KeyPath<Input, ConversationRef> & Sendable) throws(ToolError) -> GatedRoom {
        guard let name = Input.shape.fieldName(reading: argument), let room = gatedRooms[name] else {
            throw .internalFault(FaultReference.logged("a body asked for a room no room gate resolved"))
        }
        return room
    }
}

/// One granted account as a body reads it (agent access 6.0). The engine's read models join here as the seam is
/// built; a body never sees a `DatabaseReader` or SQL.
package struct AccountReads: Sendable, Hashable {
    /// The grant the reads go through.
    package let grant: AccessGrant

    /// Reads under `grant`.
    package init(grant: AccessGrant) {
        self.grant = grant
    }

    /// The account's own user ID.
    package var user: UserId { grant.user }
}

/// A conversation a room gate resolved through the grant's resolver (4.10) and checked, with the capabilities read
/// once for the check.
package struct GatedRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// What the account may do there.
    package let capabilities: RoomCapabilities

    /// A gated room.
    package init(room: RoomId, capabilities: RoomCapabilities) {
        self.room = room
        self.capabilities = capabilities
    }
}

/// The characters a result may still use (5.10): at most 48,000 per result, below Claude Code's spill to a file.
package struct ResultBudget: Sendable, Hashable {
    /// The bound of one result's text.
    package static let maximumCharacters = 48_000

    /// The characters this result may use.
    package let characters: Int

    /// The full budget of a fresh call.
    package static let full = ResultBudget(characters: maximumCharacters)
}

/// A call's progress reporter: the protocol layer's when the request asked for progress, otherwise nothing.
package struct CallProgress: Sendable {
    /// The protocol layer's reporter, when the request asked for progress.
    private let reporter: ProgressReporter?

    /// Progress through `reporter`.
    init(reporter: ProgressReporter?) {
        self.reporter = reporter
    }

    /// Reports progress with Fabric's own message, when the client asked for progress.
    package func report(progress: Int64, total: Int64?, message: StaticString?) async {
        await reporter?.report(progress: progress, total: total, message: message?.description)
    }
}
