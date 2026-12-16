internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// One probe a `probe` line names.
enum HostProbe: Sendable {
    /// The stream position.
    case position
    /// The ownership row.
    case ownership
    /// A room's main sequence.
    case timeline(RoomId)
    /// The live intents.
    case intents
    /// A room's send queue.
    case outgoing(RoomId)
    /// The import tombstones.
    case imported
    /// The inbound Megolm sessions.
    case megolmSessions
    /// The outbound key shares.
    case keyShares
    /// A room's members, coverage and health.
    case room(RoomId)
    /// The bootstrap plan.
    case bootstrapPlan
    /// The device bootstrap checklist (EI 1.12).
    case deviceBootstrap
    /// The placements and decrypted bodies of these events.
    case events([EventId])
    /// The retired-store salvage's progress (EI 1.11).
    case retiredSalvage
    /// The identity pins (EI 1.23).
    case pins
    /// The held-signature refusals (EI 1.12).
    case heldRefusals
    /// The verification flows and their phases (EI 1.24).
    case verificationFlows
    /// The incoming secret requests and what deciding them waits on (EI 1.24).
    case secretRequests
    /// This device's own secret requests and the private keys it holds (EI 1.24 step 2).
    case ownSecrets
    /// The devices the store knows (EI 1.14).
    case devices
    /// A guest store's access and upgrade state, and what a member store carried from retired guest stores (EI 1.36,
    /// DC 9.10).
    case guest
    /// The storage settings the owner imported (DC 16).
    case storage
    /// The account's live agent-access operations with their registered status (agent access 17.3, 6.3).
    case agentOperations
    /// These agent-access commands as any process reads them from committed data: each one's registered status beside
    /// its live intent row and the end kept with its payload (agent access 17.3, 6.3; AA-G23).
    case agentCommands([CommandID])
    /// The account's arrival journal: its epoch, settled watermark and rows (agent access 17.3, 8.2).
    case arrivalJournal
    /// The account's agent-access operations that wait for the user, each with its attribution (agent access 17.3,
    /// 4.7); answered by the controller, which reads them through `ParkedAgentWork`.
    case parkedAgentWork
    /// The agent host's serving plan, the one `ServingStanding` reported last (agent access 17.3, 2.3); answered by the
    /// controller, needing no account.
    case servingPlan
    /// The access requests in `agent.sqlite` as the app lists them (agent access 17.3, 4.3); answered by the controller,
    /// needing no account.
    case agentRequests
    /// The activity log in `agent.sqlite` (agent access 17.3, 11); answered by the controller, needing no account.
    case agentActivity
    /// The accounts agent work demands now, as `AccessDemand` published them to the host's standing (agent access 17.3,
    /// 2.4); answered by the controller, needing no account.
    case accessDemand
    /// Each account store's statements run and rows read, and the server's catalog and grant-set reads, since the
    /// probe's last read (agent access 17.3); answered by the controller, needing no account.
    case accessWork
    /// What the server's relays stat-ed and read, without bytes (agent access 17.3, AA-G21); answered by the controller,
    /// needing no account.
    case bridgeTransfers
    /// The account's open Fabric-side steps as each one's sheet draws it: the step, its rows and the prepared command's
    /// preview with its Fabric line (agent access 17.3, 4.7, W12.7f's part); answered by the controller with the
    /// account's step key.
    case accessSteps

    /// The probe of a `probe` line's arguments: `{"probe": name, "room": id}`.
    init(arguments: JSONView) throws(ControlFailure) {
        let name: String
        do {
            name = try arguments.decode(String.self, at: "probe")
        } catch {
            throw .badRequest("probe needs a probe name")
        }
        switch name {
        case "position": self = .position
        case "ownership": self = .ownership
        case "timeline": self = .timeline(try Self.room(arguments))
        case "intents": self = .intents
        case "outgoing": self = .outgoing(try Self.room(arguments))
        case "imported": self = .imported
        case "megolmSessions": self = .megolmSessions
        case "keyShares": self = .keyShares
        case "room": self = .room(try Self.room(arguments))
        case "bootstrapPlan": self = .bootstrapPlan
        case "deviceBootstrap": self = .deviceBootstrap
        case "retiredSalvage": self = .retiredSalvage
        case "pins": self = .pins
        case "heldRefusals": self = .heldRefusals
        case "verificationFlows": self = .verificationFlows
        case "secretRequests": self = .secretRequests
        case "ownSecrets": self = .ownSecrets
        case "devices": self = .devices
        case "guest": self = .guest
        case "storage": self = .storage
        case "agentOperations": self = .agentOperations
        case "agentCommands": self = .agentCommands(try Self.commands(arguments))
        case "arrivalJournal": self = .arrivalJournal
        case "parkedAgentWork": self = .parkedAgentWork
        case "servingPlan": self = .servingPlan
        case "agentRequests": self = .agentRequests
        case "agentActivity": self = .agentActivity
        case "accessDemand": self = .accessDemand
        case "accessWork": self = .accessWork
        case "bridgeTransfers": self = .bridgeTransfers
        case "accessSteps": self = .accessSteps
        case "events":
            do {
                self = .events(try arguments.decode([EventId].self, at: "events"))
            } catch {
                throw .badRequest("the events probe needs event IDs")
            }
        default: throw .badRequest("unknown probe \(name)")
        }
    }

    /// The `commands` argument: command IDs, each as 32 hex digits.
    private static func commands(_ arguments: JSONView) throws(ControlFailure) -> [CommandID] {
        let texts: [String]
        do {
            texts = try arguments.decode([String].self, at: "commands")
        } catch {
            throw .badRequest("the agentCommands probe needs command IDs")
        }
        var commands: [CommandID] = []
        for text in texts {
            guard let bytes = Hexadecimal.decode(text, allowingUppercase: true), let command = try? CommandID(bytes: bytes) else {
                throw .badRequest("the agentCommands probe needs command IDs of 32 hex digits")
            }
            commands.append(command)
        }
        return commands
    }

    /// The room argument.
    private static func room(_ arguments: JSONView) throws(ControlFailure) -> RoomId {
        do {
            return try arguments.decode(RoomId.self, at: "room")
        } catch {
            throw .badRequest("the probe needs a room")
        }
    }
}
