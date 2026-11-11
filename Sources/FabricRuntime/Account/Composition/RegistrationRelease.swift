package import FabricCore
package import FabricStore
internal import FabricSync
package import FabricWork

/// Which release's intent kinds and command handlers an account runtime registers (backbone 4.2, 10.3; CR-W10-3-1).
///
/// Every production composition root uses `current`. `next` stands in for the release after this one, so BB-A30 can
/// run a later and an earlier build on one root with one executable (`FabricHost --registrations next` beside a host
/// of `current`): a build that knows a command kind or a payload version the other does not. It differs from `current`
/// only in what an older build must leave alone, and it is chosen by `FabricHost` alone.
///
/// | | `current` | `next` |
/// |---|---|---|
/// | command kind `fabric.next.sendRoomEvent` | unknown: the row waits in the inbox and holds its lane | imported as `sync.sendRoomEvent` |
/// | `sync.sendRoomEvent` intent rows | read and written at the kind's declared versions | written one version later, read back to the oldest |
///
/// `adding` is this build's registrations followed by a test host's additions (`FabricHost --registrations fixtures`, the
/// fixture kinds of agent access 7, CR-W12-113): kinds no production composition links, registered after production's
/// so a duplicate fails the composition.
///
/// The redeclared version is seen only by the engine and the importer: `IntentRecords.payload(of:as:)` reads a kind's
/// static declaration, so a `next` build does not show its own media sends to the staged-media sweep. BB-A30 sends text.
///
/// ```swift
/// let kinds = try context.registrations.kinds(registered)
/// ```
package enum RegistrationRelease: Sendable, Equatable {
    /// This build's registrations.
    case current
    /// The registrations of the simulated next release.
    case next
    /// This build's registrations followed by `additions`.
    case adding(RegistrationAdditions)
}

/// Intent kinds, command handlers and agent-access kind registrations a test host adds after this build's own (agent
/// access 7, 6.3; CR-W12-113): `FabricHost --registrations fixtures` adds `FabricAgentAccessFixtures`' kinds, which no
/// production composition links. Two additions are equal by name, since their closures cannot be compared.
package struct RegistrationAdditions: Sendable, Equatable {
    /// The additions' name (`fixtures`).
    package let name: String
    /// The agent-access registrations of the added command kinds, which every table of the host joins after
    /// production's (`AgentAccessKinds.registrations`).
    package let accessKinds: [KindRegistration]
    /// Registers the added intent kinds over one lease's parts.
    let kinds: @Sendable (inout IntentKindRegistry, AddedKindContext) throws(IntentRegistrationError) -> Void
    /// Registers the added command handlers over the complete registry.
    let handlers: @Sendable (inout CommandHandlerRegistry, IntentKindRegistry) throws(CommandRegistrationError) -> Void

    /// Additions from their parts.
    package init(
        name: String, accessKinds: [KindRegistration],
        kinds: @escaping @Sendable (inout IntentKindRegistry, AddedKindContext) throws(IntentRegistrationError) -> Void,
        handlers: @escaping @Sendable (inout CommandHandlerRegistry, IntentKindRegistry) throws(CommandRegistrationError) -> Void
    ) {
        self.name = name
        self.accessKinds = accessKinds
        self.kinds = kinds
        self.handlers = handlers
    }

    /// Equal by name.
    package static func == (lhs: RegistrationAdditions, rhs: RegistrationAdditions) -> Bool {
        lhs.name == rhs.name
    }
}

/// What an added intent kind may use of one lease (`RegistrationAdditions`): the account, its clocks, its committed
/// data and its change feed, and the store's staging folder.
package struct AddedKindContext: Sendable {
    /// The account.
    package let account: AccountKey
    /// The account's own user.
    package let user: UserId
    /// The lease's clocks, the host's injected ones in a test host.
    package let time: TimeSource
    /// The lease's readers.
    package let readers: ReaderPool
    /// The lease's change feed.
    package let feed: ChangeFeed
    /// The account store's paths, whose staging folder holds staged files (DC 12.5).
    package let paths: AccountPaths
}

extension RegistrationRelease {
    /// The agent-access kind registrations of a host of this release: production's, then the additions'.
    package var accessKinds: [KindRegistration] {
        switch self {
        case .current, .next: AgentAccessKinds.registrations
        case .adding(let additions): AgentAccessKinds.registrations + additions.accessKinds
        }
    }

    /// The table of `accessKinds`.
    package func accessKindTable() throws(KindRegistrationError) -> RegisteredKinds {
        try RegisteredKinds(accessKinds)
    }
}

extension RegistrationRelease {
    /// The agent-access kind registrations of a host of this release: production's in both (agent access 6.3).
    package var accessKinds: [KindRegistration] {
        switch self {
        case .current, .next: AgentAccessKinds.registrations
        }
    }

    /// The table of `accessKinds`: the one table a host reads agent operations with, in its agent-access server, its
    /// controller and its probes, so kinds a release adds reach every reader of the host at once (AA-G23).
    package func accessKindTable() throws(KindRegistrationError) -> RegisteredKinds {
        try RegisteredKinds(accessKinds)
    }
}

extension RegistrationRelease {
    /// The command kind only the next release knows; its payload is a `sync.sendRoomEvent` command's.
    package static let nextSendCommand = CommandKindID("fabric.next.sendRoomEvent")

    /// The send kind's payload versions in the next release: this build's oldest, and one past its current (a version
    /// that does not fit `Int64` wraps negative, which the registry refuses).
    static var nextSendVersions: DeclaredPayloadVersions {
        let declared = SendRoomEventKind.payloadVersions
        return DeclaredPayloadVersions(oldestReadable: declared.oldestReadable, current: declared.current &+ 1)
    }

    /// `registered` as this release has it, an addition's kinds built over `lease`.
    func kinds(_ registered: IntentKindRegistry, lease: @autoclosure () -> AddedKindContext) throws(CompositionFailure) -> IntentKindRegistry {
        switch self {
        case .current:
            return registered
        case .adding(let additions):
            var kinds = registered
            do {
                try additions.kinds(&kinds, lease())
            } catch {
                throw .kinds(error)
            }
            return kinds
        case .next:
            do {
                return try registered.redeclaring(SendRoomEventKind.id, versions: Self.nextSendVersions)
            } catch {
                throw .release(error)
            }
        }
    }

    /// `registered` as this release has it.
    func handlers(_ registered: CommandHandlerRegistry, kinds: IntentKindRegistry) throws(CompositionFailure) -> CommandHandlerRegistry {
        switch self {
        case .current:
            return registered
        case .adding(let additions):
            var handlers = registered
            do {
                try additions.handlers(&handlers, kinds)
            } catch {
                throw .handlers(error)
            }
            return handlers
        case .next:
            do {
                return try registered.aliasing(SendRoomEventCommand.kind, as: Self.nextSendCommand)
            } catch {
                throw .release(error)
            }
        }
    }
}
