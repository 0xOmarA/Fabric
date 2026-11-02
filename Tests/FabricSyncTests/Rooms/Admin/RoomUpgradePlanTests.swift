import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The headless upgrade plan (`room_upgrades.yaml`, client-server `_index.md` "Room versions"; the A31 repairs R039 and
/// R057): it proposes the server's default version, carries the room's co-creators where both versions have them, and
/// refuses an unlisted, an equal or older target and a user below the tombstone's level before anything is queued.
@Suite(.scratchDirectory)
struct RoomUpgradePlanTests {
    /// The room.
    static let room = try! RoomId("!plan:example.org")
    /// The account, the upgrader.
    static let me = UpgradeRooms.me
    /// The create event's sender.
    static let alice = try! UserId("@alice:example.org")
    /// A co-creator.
    static let carol = try! UserId("@carol:example.org")

    /// A plan of a room of version `current` with `creators`, on a server whose default is `default` and whose available
    /// versions are `available`, the user's right to tombstone being `tombstone`.
    static func plan(
        current: RoomVersion, creators: [UserId], default version: String, available: [String], tombstone: CapabilityVerdict = .allowed
    ) throws -> RoomUpgradePlan {
        let offered = ServerRoomVersions.advertised(
            RoomVersionsCapability(
                defaultVersion: try RoomVersionId(version), available: JSONMap(Dictionary(uniqueKeysWithValues: available.map { (JSONKey($0), RoomVersionStability.stable) }))))
        let creatorRules: RoomVersionRules =
            switch current {
            case .known(let known): known.rules
            case .unknown: KnownRoomVersion.v11.rules
            }
        let additional = creators.dropFirst().map { #""\#($0.rawValue)""# }.joined(separator: ",")
        let content = try JSONDocument.parse(Array(#"{"additional_creators":[\#(additional)]}"#.utf8)).root
        let roomCreators = try creatorRules.creators(createSender: creators[0], content: content)
        return RoomUpgradePlan(
            room: room, upgrader: me, advice: RoomVersionAdvice(current: current, versions: offered, tombstone: tombstone), versions: offered,
            creators: .known(roomCreators), tombstone: tombstone)
    }

    /// The command to `version`, `creators` named.
    static func upgrade(to version: String, creators: [UserId]) -> RoomAdminCommand {
        RoomAdminCommand(.upgradeRoom(room, version: version, additionalCreators: creators))
    }

    /// Without a chosen version the upgrade targets the capability's default, which the plan proposes.
    @Test func upgradeDefaultsToTheCapabilityDefault() throws {
        // Arrange
        let plan = try Self.plan(current: .known(.v9), creators: [Self.alice], default: "11", available: ["9", "10", "11"])

        // Act
        let command = try plan.command(to: .serverDefault, creators: .carried)

        // Assert
        #expect(plan.proposedTarget == .known(.v11))
        #expect(command == Self.upgrade(to: "11", creators: []))
    }

    /// A version 12 room's creators other than the upgrader go to a target that has `additional_creators`, a version this
    /// build does not know included; the caller may change them, and the upgrader is never listed.
    @Test func upgradePlanCarriesExistingAdditionalCreatorsByDefault() throws {
        // Arrange
        let plan = try Self.plan(current: .known(.v12), creators: [Self.alice, Self.me, Self.carol], default: "13", available: ["12", "13"])

        // Act
        let carried = try plan.command(to: .serverDefault, creators: .carried)
        let chosen = try plan.command(to: .version(RoomVersion(try RoomVersionId("13"))), creators: .chosen([Self.carol, Self.me, Self.carol]))

        // Assert
        #expect(carried == Self.upgrade(to: "13", creators: [Self.alice, Self.carol]))
        #expect(chosen == Self.upgrade(to: "13", creators: [Self.carol]))
    }

    /// A room before version 12 carries no creators (its create sender holds an ordinary level), and a known target
    /// without `additional_creators` sends none even when the caller chose some.
    @Test func upgradePlanIgnoresCreatorsForAVersionWithoutThem() throws {
        // Arrange
        let older = try Self.plan(current: .known(.v11), creators: [Self.alice], default: "12", available: ["11", "12"])
        let toEleven = try Self.plan(current: .known(.v10), creators: [Self.alice], default: "11", available: ["10", "11"])

        // Act
        let carried = try older.command(to: .serverDefault, creators: .carried)
        let chosen = try toEleven.command(to: .serverDefault, creators: .chosen([Self.carol]))

        // Assert
        #expect(carried == Self.upgrade(to: "12", creators: []))
        #expect(chosen == Self.upgrade(to: "11", creators: []))
    }

    /// The plan proposes the server's default even when the user might pick another listed version.
    @Test func upgradePlanProposesTheServerDefault() throws {
        // Arrange
        let plan = try Self.plan(current: .known(.v10), creators: [Self.alice], default: "12", available: ["10", "11", "12"])

        // Act
        let proposed = plan.proposedTarget
        let chosen = try plan.command(to: .version(.known(.v11)), creators: .carried)

        // Assert
        #expect(proposed == .known(.v12))
        #expect(chosen == Self.upgrade(to: "11", creators: []))
    }

    /// A version the server does not list, the room's own version, an older one and a user below the tombstone's level
    /// are each refused with their own reason; a right that is not known yet leaves the answer to the server.
    @Test func upgradeToAnUnlistedVersionIsRefusedBeforeQueueing() throws {
        // Arrange
        let below = CapabilityDenial.belowLevel(RequiredLevel(source: .send(wireType: "m.room.tombstone"), level: 100))
        let plan = try Self.plan(current: .known(.v10), creators: [Self.alice], default: "11", available: ["9", "10", "11"])
        let denied = try Self.plan(current: .known(.v10), creators: [Self.alice], default: "11", available: ["10", "11"], tombstone: .denied(below))
        let unknown = try Self.plan(current: .known(.v10), creators: [Self.alice], default: "11", available: ["10", "11"], tombstone: .unknown(.power(.notYetLoaded)))

        // Act
        let unlisted = Self.refusal { () throws(UpgradeRefusal) -> RoomAdminCommand in try plan.command(to: .version(.known(.v12)), creators: .carried) }
        let same = Self.refusal { () throws(UpgradeRefusal) -> RoomAdminCommand in try plan.command(to: .version(.known(.v10)), creators: .carried) }
        let older = Self.refusal { () throws(UpgradeRefusal) -> RoomAdminCommand in try plan.command(to: .version(.known(.v9)), creators: .carried) }
        let belowLevel = Self.refusal { () throws(UpgradeRefusal) -> RoomAdminCommand in try denied.command(to: .serverDefault, creators: .carried) }
        let unknownRight = try unknown.command(to: .serverDefault, creators: .carried)

        // Assert
        #expect(unlisted == .versionNotOffered(.known(.v12)))
        #expect(same == .notNewer(current: .known(.v10), target: .known(.v10)))
        #expect(older == .notNewer(current: .known(.v10), target: .known(.v9)))
        #expect(belowLevel == .cannotUpgrade(below))
        #expect(unknownRight == Self.upgrade(to: "11", creators: []))
    }

    /// The plan read from the store names the room's version and creators from its `m.room.create`, the user's right to
    /// tombstone from its power levels, and the server's versions from the stored capabilities; capabilities never read
    /// leave it unknown.
    @Test func planReadsTheRoomsVersionCreatorsAndTombstoneRight() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let create = #"{"room_version":"12","additional_creators":["@me:example.org","@carol:example.org"]}"#
        try await UpgradeRooms.join(Self.room, create: create, creator: Self.alice.rawValue, in: harness)
        let capabilities = try ServerCapabilities(json: try JSONDocument.parse(Array(#"{"capabilities":{"m.room_versions":{"default":"12","available":{"12":"stable","13":"unstable"}}}}"#.utf8)).root)

        // Act
        let read = try await harness.read { snapshot throws(StoreFailure) in
            try RoomUpgradePlan.read(Self.room, account: Self.me, capabilities: .known(capabilities), in: snapshot)
        }
        let unread = try await harness.read { snapshot throws(StoreFailure) in
            try RoomUpgradePlan.read(Self.room, account: Self.me, capabilities: .unknown(.notYetLoaded), in: snapshot)
        }

        // Assert
        guard case .plan(let plan) = read else {
            Issue.record("no plan: \(read)")
            return
        }
        #expect(plan.advice.current == .known(.v12))
        #expect(plan.advice.standing == .stable)
        #expect(plan.tombstone == .allowed)
        #expect(plan.creators.map(\.users) == .known([Self.alice, Self.me, Self.carol]))
        #expect(try plan.command(to: .version(RoomVersion(try RoomVersionId("13"))), creators: .carried) == Self.upgrade(to: "13", creators: [Self.alice, Self.carol]))
        #expect(unread == .unknown(.serverVersions))
    }

    /// The refusal `body` throws, nil when it throws none.
    private static func refusal(_ body: () throws(UpgradeRefusal) -> RoomAdminCommand) -> UpgradeRefusal? {
        do {
            _ = try body()
            return nil
        } catch {
            return error
        }
    }
}
