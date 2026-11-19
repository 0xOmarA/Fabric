internal import FabricAccount
package import FabricCore
package import FabricJSON
package import FabricStore
internal import FabricSync
package import FabricWork
internal import os

/// The kinds of action a program's command is about, as the asks of agent access 4.2 name them: the one rule both the
/// tools (which ask first) and the import gate (which refuses what was not asked) read. A command asks when any of its
/// kinds asks under the program's grant. A command that concerns none (a message into a joined conversation, a
/// history fill, a withdrawal) never asks.
///
/// | Command | Kinds |
/// |---------|-------|
/// | `sync.openDM` (a direct chat with someone new) | messaging someone new, creating |
/// | `sync.createRoom` | creating |
/// | `sync.membership` join answering an invitation | messaging someone new, answering invitations, joining |
/// | `sync.membership` join of a room not invited to | joining |
/// | `sync.membership` leave answering an invitation (decline) | answering invitations |
/// | `sync.setState` `m.room.name` | renaming |
/// | `edge.profileEdit` of the display name | changing the display name |
package enum AskRules {
    /// The kinds `payload`, a command of `kind`, is about; none for a kind no ask concerns or a payload that does not
    /// decode (the importer leaves an undecodable payload in the inbox anyway).
    package static func kinds(of kind: CommandKindID, payload: JSONValue) -> Set<AskKind> {
        guard let document = try? JSONDocument.parse(payload.encoded()) else {
            return []
        }
        let json = document.root
        switch kind {
        case OpenDMCommand.kind:
            return [.newPeople, .creating]
        case CreateRoomCommand.kind:
            return [.creating]
        case JoinAddressCommand.kind:
            return [.joining]
        case MembershipCommand.kind:
            guard let membership = try? MembershipCommand(json: json) else {
                return []
            }
            switch membership.action {
            case .join: return membership.answersInvitation ? [.newPeople, .invitations, .joining] : [.joining]
            case .leave: return membership.answersInvitation ? [.invitations] : []
            case .invite, .kick, .ban, .unban, .knock, .forget: return []
            }
        case SetStateCommand.kind:
            guard let state = try? SetStateCommand(json: json), state.eventType.rawValue == "m.room.name" else {
                return []
            }
            return [.renaming]
        case AccountOperationCommand<ProfileEditOperation>.kind:
            guard let edit = try? AccountOperationCommand<ProfileEditOperation>(json: json) else {
                return []
            }
            switch edit.operation {
            case .set(let field, _), .remove(let field): return field == ProfileEditSuccess.displayNameField ? [.displayName] : []
            }
        default:
            return []
        }
    }
}

/// The import gate of program commands (agent access 4.2, 4.7; `AgentCommandGate`): a command about a kind of action
/// the program's grant asks about is imported only when the person allowed it (a Fabric-side step for that very
/// command, allowed or done) or when the grant now asks about none of its kinds. Otherwise it is refused: dropped
/// unimported, reading `cancelled`. So an approval stored in an older form, read by an older build's background part
/// as asking nothing, never lets that part's commands through this build; and a program removed, or with no grant on
/// the account, gets none of its asking commands through.
///
/// It reads `agent.sqlite`'s steps and the registry's grant rows, the body opened under the account's sealing key. A
/// file it cannot read now leaves the command waiting in the inbox (`later`), never imported unchecked.
package struct AgentAskImportGate: AgentCommandGate {
    /// The data root.
    private let paths: FabricPaths
    /// The process's connection profile.
    private let profile: ConnectionProfile
    /// The account's sealing key.
    private let sealing: any SealingKeyProvider

    /// A gate over the files of `paths`, opening grants with `sealing`.
    package init(paths: FabricPaths, profile: ConnectionProfile, sealing: any SealingKeyProvider) {
        self.paths = paths
        self.profile = profile
        self.sealing = sealing
    }

    /// Each command's verdict: no kinds, admit; an allowed or done step for it, admit; a refused, withdrawn or lapsed
    /// one, refuse; otherwise the grant decides.
    package func verdicts(_ commands: [GatedCommand], account: AccountKey) async -> [CommandID: GatedVerdict] {
        var verdicts: [CommandID: GatedVerdict] = [:]
        var asking: [(GatedCommand, Set<AskKind>)] = []
        for command in commands {
            let kinds = AskRules.kinds(of: command.kind, payload: command.payload)
            if kinds.isEmpty {
                verdicts[command.id] = .admit
            } else {
                asking.append((command, kinds))
            }
        }
        guard !asking.isEmpty else {
            return verdicts
        }
        let store: AgentStatusStore
        let snapshot: AccessRegistrySnapshot
        do {
            store = try await AgentStatusStore.open(paths, profile: profile)
            snapshot = try await AgentAccessRegistry.open(paths, profile: profile).snapshot()
        } catch {
            Log.agentAccess.error("the program commands wait: their grants could not be read: \(cases: error)")
            for (command, _) in asking {
                verdicts[command.id] = .later
            }
            return verdicts
        }
        let keys = AccessKeyring(account: account, source: OneAccountSealing(account: account, sealing: sealing))
        for (command, kinds) in asking {
            verdicts[command.id] = await Self.verdict(command, kinds: kinds, account: account, store: store, snapshot: snapshot, keys: keys)
        }
        return verdicts
    }

    /// One command's verdict.
    static func verdict(
        _ command: GatedCommand, kinds: Set<AskKind>, account: AccountKey, store: AgentStatusStore, snapshot: AccessRegistrySnapshot, keys: AccessKeyring
    ) async -> GatedVerdict {
        let step: AccessStepRow?
        do {
            step = try await store.accessStep(command: command.id)
        } catch {
            return .later
        }
        if let step {
            switch step.state {
            case .allowed, .done: return .admit
            case .pending: return .later
            case .refused, .withdrawn, .expired: return .refuse
            }
        }
        guard snapshot.clients.contains(where: { $0.identity.key == command.origin.client && $0.decision == .approved }),
            let row = snapshot.grants.first(where: { $0.client == command.origin.client && $0.account == account }),
            let body = GrantVerifier.open(row, keys: keys)
        else {
            return .refuse
        }
        return kinds.isSubset(of: body.options.asks.notAsked) ? .admit : .refuse
    }
}

/// One account's sealing key as a source, for a reader that opens one account's grants.
struct OneAccountSealing: AccountSealingSource {
    /// The account.
    let account: AccountKey
    /// Its key.
    let sealing: any SealingKeyProvider

    /// The key of `account`; the same provider for any other, whose rows then do not open.
    func sealing(for other: AccountKey) -> any SealingKeyProvider {
        sealing
    }
}
