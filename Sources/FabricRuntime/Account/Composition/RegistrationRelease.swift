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

    /// `registered` as this release has it.
    func kinds(_ registered: IntentKindRegistry) throws(CompositionFailure) -> IntentKindRegistry {
        switch self {
        case .current:
            return registered
        case .next:
            do {
                return try registered.redeclaring(SendRoomEventKind.id, versions: Self.nextSendVersions)
            } catch {
                throw .release(error)
            }
        }
    }

    /// `registered` as this release has it.
    func handlers(_ registered: CommandHandlerRegistry) throws(CompositionFailure) -> CommandHandlerRegistry {
        switch self {
        case .current:
            return registered
        case .next:
            do {
                return try registered.aliasing(SendRoomEventCommand.kind, as: Self.nextSendCommand)
            } catch {
                throw .release(error)
            }
        }
    }
}
