import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricProtocol
import FabricRuntime
import FabricSync
import FabricTestTime
import FabricWork
import Foundation

/// The principal a test connection carries: a name the fixed grant directory keys on.
struct TestPrincipal: PeerPrincipal {
    /// The client's name.
    let name: String
}

/// Grants fixed by the test, keyed by the principal's name; a measured client is `measured`, not approved unless the
/// test names it; any other principal is unidentifiable.
struct FixedGrants: GrantDirectory {
    /// The standings by principal name.
    let standings: [String: ClientStanding]

    /// The standing of `principal`'s name, or unidentifiable.
    func standing(of principal: PeerMeasurement) async -> ClientStanding {
        if case .measured(let client)? = principal.principal as? ClientMeasurement {
            return standings["measured"] ?? .notApproved(client.key)
        }
        guard let test = principal.principal as? TestPrincipal else {
            return .unidentifiable
        }
        return standings[test.name] ?? .unidentifiable
    }
}

/// Gate facts fixed by the test: capabilities per account and capabilities per room ID, either the same for every
/// account or what one account's resolver sees; an unknown room is not found.
struct FixedFacts: AccountFactsSource {
    /// Capabilities by account.
    let accounts: [AccountKey: AccountCapabilities]
    /// Capabilities by room, for an account with no entry in `roomsByAccount`.
    let rooms: [RoomId: RoomCapabilities]
    /// The rooms one account's resolver sees, which replace `rooms` for that account.
    let roomsByAccount: [AccountKey: [RoomId: RoomCapabilities]]

    /// Facts with `rooms` seen alike by every account unless `roomsByAccount` gives the account its own.
    init(
        accounts: [AccountKey: AccountCapabilities], rooms: [RoomId: RoomCapabilities],
        roomsByAccount: [AccountKey: [RoomId: RoomCapabilities]] = [:]
    ) {
        self.accounts = accounts
        self.rooms = rooms
        self.roomsByAccount = roomsByAccount
    }

    /// The account's capabilities, or `account_unavailable(storage)` for an account the test did not give.
    func capabilities(of grant: AccessGrant) async throws(ToolError) -> AccountCapabilities {
        guard let capabilities = accounts[grant.account] else {
            throw .accountUnavailable(.storage)
        }
        return capabilities
    }

    /// The room a room ID names as `grant`'s account sees it; an alias or an unknown ID is not found.
    func room(_ reference: ConversationRef, under grant: AccessGrant) async throws(ToolError) -> GatedRoom {
        guard case .room(let room) = reference, let capabilities = (roomsByAccount[grant.account] ?? rooms)[room] else {
            throw .conversationNotFound
        }
        return GatedRoom(room: room, capabilities: capabilities)
    }
}

/// The accounts, clients, rooms and server of the framework tests.
enum AccessWorld {
    /// Alice's first account.
    static let alice = try! UserId("@alice:example.org")
    /// Alice's second account.
    static let aliceWork = try! UserId("@alice:work.example.org")
    /// A room alice has joined.
    static let room = try! RoomId("!design:example.org")
    /// The approved test client.
    static let client = ClientKey(sha256Digest: Array(repeating: 7, count: 32))
    /// Alice's first account key.
    static let aliceKey = try! AccountKey("11111111111111111111111111111111")
    /// Alice's second account key.
    static let aliceWorkKey = try! AccountKey("22222222222222222222222222222222")
    /// Bob, another person signed in on the same Mac.
    static let bob = try! UserId("@bob:example.org")
    /// Bob's account key.
    static let bobKey = try! AccountKey("33333333333333333333333333333333")

    /// A grant of `scope` on `user`'s account, consenting to every class `scope` offers.
    static func grant(_ user: UserId, key: AccountKey, scope: AccessScope) -> AccessGrant {
        let classes = Set(ActionClass.allCases.filter { ScopeAdmission.admission(of: $0, at: scope) != .refused })
        return AccessGrant(client: client, account: key, user: user, scope: scope, consentedClasses: classes, generation: 1)
    }

    /// An approved standing with `grants`.
    static func approved(_ grants: [AccessGrant]) -> ClientStanding {
        guard let client = ApprovedClient(key: client, grants: grants, name: "Test Client") else {
            return .notApproved(client)
        }
        return .approved(client)
    }

    /// One client approved Read Only on alice's first account and on bob's.
    static let aliceAndBob = approved([grant(alice, key: aliceKey, scope: .read), grant(bob, key: bobKey, scope: .read)])

    /// A member's capabilities on a server advertising v1.16 with `capabilities`.
    static func member(_ capabilities: ServerCapabilities = ServerCapabilities()) -> AccountCapabilities {
        AccountCapabilities(
            access: .member, versions: .known(SupportedVersions(versions: ["v1.1", "v1.16"])),
            policy: AccountManagementPolicy(
                versions: .known(SupportedVersions(versions: ["v1.1", "v1.16"])), capabilities: .known(capabilities),
                authMetadata: .confirmedAbsent))
    }

    /// A guest's capabilities on a v1.16 server.
    static let guest = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.16"])))

    /// Capabilities in `room` for alice joined with `levels` (power-levels content) in a version 11 room.
    static func joined(levels: String, membership: CapabilityMembership = .joined) throws -> RoomCapabilities {
        let rules = KnownRoomVersion.v11.rules
        let creators = try rules.creators(
            createSender: try UserId("@creator:example.org"), content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let powerLevels = try rules.powerLevels(from: try JSONDocument.parse(Array(levels.utf8)).root, creators: creators)
        return RoomCapabilities(
            user: alice, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: powerLevels)), membership: membership,
            encryption: .unencrypted)
    }

    /// A server over `catalog` with `standing` for the principal `approved`, the given facts, on `time`, composed with a
    /// fresh command world.
    static func server(
        _ catalog: AccessCatalog, standing: ClientStanding, facts: FixedFacts, time: ManualTimeSource = ManualTimeSource()
    ) -> AccessServer {
        CommandWorld(time: time).server(catalog, standings: ["approved": standing], facts: facts)
    }

    /// The peer of the test client's connection `connection`.
    static func peer(_ name: String = "approved", connection: Int = 1) -> PeerContext {
        PeerContext(
            principal: PeerMeasurement(principal: TestPrincipal(name: name)), mode: .standard, relay: try! RelayIdentity(bytes: Data(count: 16)),
            connection: connection)
    }

    /// A modern `tools/call` of `name` with the JSON object `arguments`.
    static func call(_ name: String, _ arguments: String) throws -> ToolCall {
        let document = try JSONDocument.parse(Array(arguments.utf8))
        return ToolCall(
            name: name, arguments: document.root, peer: RequestPeer(era: .modern, capabilities: .none, declaredClient: nil),
            line: LineSequence(1), inputResponses: [:], requestState: nil, progress: nil)
    }
}

extension CallOutcome {
    /// The finished body, or `nil` for any other outcome.
    var body: ToolResultBody? {
        guard case .complete(let body) = self else {
            return nil
        }
        return body
    }

    /// The `app.fabric/error` code of an error body.
    var errorCode: String? {
        guard let body, body.status == .error, case .object(let error)? = body.meta["app.fabric/error"], case .string(let code)? = error["code"] else {
            return nil
        }
        return code
    }

    /// A member of the `app.fabric/error` object.
    func errorMember(_ key: JSONKey) -> JSONValue? {
        guard let body, case .object(let error)? = body.meta["app.fabric/error"] else {
            return nil
        }
        return error[key]
    }
}
