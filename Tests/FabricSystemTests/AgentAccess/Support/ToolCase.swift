import FabricCore
import FabricJSON
import FabricStore
import FabricTestStore

/// What the generic tests need from one tool's scenario file (agent access 17.4): the tool's `ToolCase`, registered
/// in an extension of the file's suite. `scripts/generate-tool-case-index.sh` finds every conformance and lists it in
/// `ToolCaseIndex`, because Swift cannot enumerate a protocol's conformers; lint L31 (AA-L1) fails when a catalog
/// tool's scenario file registers none. Only the metatype crosses tasks (the index is a static list of them), so the
/// protocol asks for a sendable metatype and leaves the suite type itself unconstrained.
protocol ToolCaseProvider: SendableMetatype {
    /// The tool's case.
    static var toolCase: ToolCase { get }
    /// Every case of the tool the generic tests run, `toolCase` first; a tool with several values a case must reach
    /// (`fixture_moderate`'s four moderation values, AA-G23) lists one per value.
    static var toolCases: [ToolCase] { get }
}

extension ToolCaseProvider {
    /// One case: the tool's `toolCase`.
    static var toolCases: [ToolCase] {
        [toolCase]
    }
}

/// A read model's leak probe, declared beside the first scenario test that reads the model, never in `Support/`
/// (agent access 4.10, 17.4): the generated index collects it, so AA-G22 checks every `AgentReadable` type a tool
/// reads without an edit to the kit. The provider names FabricTestStore's `LeakProbe` by type, so the model it covers
/// is the probe's own `Model` and cannot drift from what the probe reads.
protocol LeakProbeProvider: SendableMetatype {
    /// The probe, whose `Model` is the read model covered.
    associatedtype Probe: LeakProbe
}

extension LeakProbeProvider {
    /// The `AgentReadable` type the probe covers, which AA-T16 compares with the types the seam vends.
    static var readModel: any AgentReadable.Type {
        Probe.Model.self
    }
}

/// How the generic tests call one tool successfully and see its effect (agent access 17.4). Test data only: nothing
/// here is compiled into FabricAgentAccess. Arguments are symbolic over the standard world's roles and bound to its
/// real identifiers when a test runs, so no runtime identifier appears in production code; an argument a case does
/// not register is synthesised from the tool's schema.
struct ToolCase: Sendable {
    /// The tool's wire name.
    let tool: String
    /// The registered arguments by member name; the rest are synthesised.
    let arguments: [String: ToolArgument]
    /// What a person would see when the call acted.
    let effect: EffectProbe
    /// Setup the world roles do not give, run before the case's call over the rooms its arguments were bound to (a
    /// person banned first, so an unban acts); `nil` for none.
    let setup: CaseSetup?

    /// The case of `tool`; with no arguments and the default probe it is the explicit "all synthesised" case.
    init(_ tool: String, arguments: [String: ToolArgument] = [:], effect: EffectProbe = .proxyLog, setup: CaseSetup? = nil) {
        self.tool = tool
        self.arguments = arguments
        self.effect = effect
        self.setup = setup
    }
}

/// A case's setup (agent access 17.4): an async closure over the kit's world API and the rooms the case's arguments
/// were bound to.
typealias CaseSetup = @Sendable (MCPScenario, BoundRooms) async throws -> Void

/// The rooms a case's room roles were bound to when it runs, so its setup acts in the same scratch room as its call.
struct BoundRooms: Sendable {
    /// The room each role was bound to.
    let byRole: [WorldRoom: RoomId]

    /// The room `role` was bound to; a role the case's arguments never named is a broken case.
    func room(_ role: WorldRoom) throws -> RoomId {
        guard let room = byRole[role] else {
            throw ToolCaseFailure.roleNotBound(role)
        }
        return room
    }
}

/// Why a case could not run.
enum ToolCaseFailure: Error, Equatable {
    /// A setup asked for a room role the case's arguments did not bind.
    case roleNotBound(WorldRoom)
}

/// One symbolic argument (agent access 17.4), bound to the world when a test runs.
enum ToolArgument: Sendable, Hashable {
    /// A room of the world.
    case room(WorldRoom)
    /// A person of the world.
    case person(WorldPerson)
    /// A fresh second device of alice's from the world's pool, unverified and never reused.
    case ownDevice(WorldDevice)
    /// An event of the world.
    case event(WorldEvent)
    /// A matrix.to link to an event of the world, as Copy Link writes it.
    case messageLink(WorldEvent)
    /// A name no earlier case used.
    case freshName
    /// A file of the kit's corpus.
    case file(WorldFile)
    /// A fixed value, for an argument no role gives (a count, a flag).
    case literal(JSONValue)
    /// A directory search term that every public room of the scenario's tenant matches, and no other tenant's but one
    /// whose tag extends this one's: the tenant's `-<tag>`, which every name it makes ends with. Binding it builds the
    /// world's public room and its directory entries, so a search finds them (and AA-G17's marker room, 4.9).
    case directorySearchTerm
    /// The calling client's event cursor, taken with `wait_for_events` before the case's setup runs, so the call reads
    /// what the setup made. Only a bind given the client that calls (`bind(_:for:runningSetup:caller:)`) takes one; a
    /// bind without it leaves the argument out, and the wait reads from now: a cursor opens only for the client it was
    /// given to (4.8), and a body that calls through several clients has no one client to take it for.
    case eventCursorBeforeSetup
}

/// A room role of the standard world (agent access 17.3).
enum WorldRoom: Sendable, Hashable {
    /// The plain room alice shares with bob.
    case plain
    /// The encrypted room alice shares with bob.
    case encrypted
    /// A fresh room from the pool, with bob joined, for a case that writes.
    case scratch
}

/// A person role of the standard world.
enum WorldPerson: Sendable, Hashable {
    /// nio's bob, who shares rooms with alice.
    case bob
    /// nio's carol, never messaged.
    case carol
}

/// A device role of the standard world.
enum WorldDevice: Sendable, Hashable {
    /// One new login of alice's per case.
    case fresh
}

/// An event role of the standard world.
enum WorldEvent: Sendable, Hashable {
    /// The latest event of a room.
    case latestIn(WorldRoom)
}

/// A file of the kit's corpus.
enum WorldFile: Sendable, Hashable {
    /// A JPEG that carries GPS metadata.
    case jpeg
}

/// How the generic oracle sees a tool's effect (agent access 17.4). The default compares the fault proxy's log of
/// state-changing requests and never counts them, since one command may make several; a probe names what a person
/// would see instead.
enum EffectProbe: Sendable, Hashable {
    /// The proxy's log of state-changing requests (method, path template, room).
    case proxyLog
    /// One state event of this type in the room.
    case stateEvent(String, in: WorldRoom)
    /// One new event in the room at nio.
    case message(in: WorldRoom)
    /// One attachment event whose bytes nio downloads and compares.
    case media(in: WorldRoom)
    /// One to-device message of this type at nio's device.
    case toDevice(String)
    /// The call's structured answer holds, at this member, the value the case's setup gave the world: what a read that
    /// changes nothing a person sees must show (`fixture_whoami`'s display name read from the server, 7.8).
    case answer(member: String, equals: SetupValue)
}

/// A value a case's setup gives the world and its probe reads back (agent access 17.4), symbolic over the scenario, so
/// the setup and the probe name the same value when the case runs and no value of an earlier case can pass for it.
/// A setup writes every text a tool may read back (a message, a name, an invitation's reason) as one of these: AA-G17
/// makes each carry a marker (`MCPScenario.markSetupValues(with:)`), so the text the case's tool reads is checked.
enum SetupValue: Sendable, Hashable {
    /// `base` made unique to the scenario's tenant (`TestTenant.name`).
    case tenantName(String)
}
