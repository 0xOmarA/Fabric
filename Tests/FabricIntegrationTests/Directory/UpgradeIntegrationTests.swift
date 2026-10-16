import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Room upgrades against tuwunel (`room_upgrades.yaml`, DC 9.8): the upgrade as an intent, the room list showing
/// one entry for the chain, the settings that move to the new room, and an upgrade loop that must not stop sync.
@Suite(.scratchDirectory)
struct UpgradeIntegrationTests {
    /// An upgrade replaces the room: the old room carries the server's tombstone naming the replacement, the user is
    /// joined to the new room, and the intent keeps the replacement for the producer.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func roomUpgradesBehaveAgainstTuwunel() async throws {
        try await EngineFixture.with(suite: "w122-upgrade") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let old = try await fixture.createRoom(name: "Plans")
            try await owner.awaitJoin(old)

            // Act
            let outcome = try await owner.running { _ in
                let upgrade = try await owner.submit(RoomAdminCommand(.upgradeRoom(old, version: "11", additionalCreators: [])), lane: .independent)
                let settled = try await owner.settled(upgrade, "the upgrade settles", timeout: .seconds(90))
                let payload = try await owner.read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: upgrade, as: RoomAdminKind.self, in: snapshot) }
                return UpgradeOutcome(settled: settled, payload: payload)
            }
            await owner.release()
            guard case .found(let kept) = outcome.payload, case .upgraded(let replacement) = kept.stage else {
                Issue.record("the intent kept no replacement: \(outcome.payload)")
                return
            }
            let tombstone = try await fixture.stateContent("m.room.tombstone", of: old)
            let joined = try await fixture.joinedRooms()

            // Assert
            #expect(outcome.settled == .succeeded)
            #expect(replacement != old)
            #expect(tombstoneNames(tombstone, replacement))
            #expect(joined.contains(replacement.rawValue))
        }
    }

    /// Upgrading shows one entry for the chain in the room list, the new room, and carries the old room's tag, its
    /// room-specific push rules and their enabled state to it as shared-document edits, leaving the old room's
    /// settings where they were.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func upgradeShowsOneEntryCarriesTagsAndRules() async throws {
        try await EngineFixture.with(suite: "w122-upgrade-settings") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let old = try await fixture.createRoom(name: "Old Plans")
            try await fixture.tag(old, "m.favourite", order: "0.5")
            let condition: JSONValue = [["kind": "event_match", "key": "room_id", "pattern": .string(old.rawValue)]]
            try await fixture.putPushRule("override", old.rawValue, ["actions": [], "conditions": condition])
            try await fixture.putPushRule("room", old.rawValue, ["actions": ["notify"]])

            // Act
            let outcome = try await owner.running { _ in
                try await eventually("the store holds the old room, its tag and its rules", timeout: .seconds(60)) {
                    let joined = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: old, snapshot) } == 1
                    let tagged = try await owner.roomDocument("m.tag", of: old)?.contains("m.favourite") == true
                    let ruled = try await owner.globalDocument("m.push_rules")?.contains(old.rawValue) == true
                    return joined && tagged && ruled
                }
                let upgrade = try await owner.submit(RoomAdminCommand(.upgradeRoom(old, version: "11", additionalCreators: [])), lane: .independent)
                let settled = try await owner.settled(upgrade, "the upgrade settles", timeout: .seconds(90))
                let payload = try await owner.read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: upgrade, as: RoomAdminKind.self, in: snapshot) }
                guard case .found(let kept) = payload, case .upgraded(let replacement) = kept.stage else {
                    throw UpgradeTestFailure.noReplacement
                }
                try await eventually("the migration and its edits are done and the list shows the new room", timeout: .seconds(120)) {
                    let migrations = try await owner.liveIntents("sync.migrateRoomSettings")
                    let edits = try await owner.liveIntents("sync.sharedDocumentEdit")
                    let listed = try await owner.listedRooms()
                    return migrations == 0 && edits == 0 && listed.contains(replacement)
                }
                return UpgradeSettingsOutcome(settled: settled, replacement: replacement, listed: try await owner.listedRooms())
            }
            await owner.release()
            let tags = try await fixture.tags(of: outcome.replacement)
            let oldTags = try await fixture.tags(of: old)
            let roomRules = try await fixture.pushRules("room")
            let overrideRules = try await fixture.pushRules("override")

            // Assert
            #expect(outcome.settled == .succeeded)
            #expect(outcome.listed.contains(outcome.replacement))
            #expect(!outcome.listed.contains(old))
            #expect(tags == ["m.favourite": ["order": .number(try JSONNumber("0.5"))]])
            #expect(oldTags == ["m.favourite": ["order": .number(try JSONNumber("0.5"))]])
            #expect(Self.ruleIds(roomRules).contains(outcome.replacement.rawValue))
            #expect(Self.ruleIds(roomRules).contains(old.rawValue))
            let carried = overrideRules.first { Self.ruleId($0) == outcome.replacement.rawValue }
            #expect(carried.flatMap(Self.conditionPatterns) == [outcome.replacement.rawValue])
            #expect(Self.ruleIds(overrideRules).contains(old.rawValue))
        }
    }

    /// Two rooms that name each other as their replacement do not stop sync: both are joined, a message sent into
    /// each afterwards is placed in the store, and the room list always keeps the room with the higher room ID, so a
    /// loop never hides every room of it. (The list may also still show the other room of the loop: `RoomListOrder`
    /// re-evaluates a predecessor only through the successor's `m.room.create`, which a tombstone-only loop lacks;
    /// reported to the list's owner, DC 9.8.)
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func tombstoneLoopKeepsSyncing() async throws {
        try await EngineFixture.with(suite: "w122-tombstone-loop") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let first = try await fixture.createRoom(name: "Loop One")
            let second = try await fixture.createRoom(name: "Loop Two")
            try await fixture.sendState("m.room.tombstone", content: ["body": "moved", "replacement_room": .string(second.rawValue)], to: first)
            try await fixture.sendState("m.room.tombstone", content: ["body": "moved back", "replacement_room": .string(first.rawValue)], to: second)
            let highest = max(first, second)

            // Act
            let outcome = try await owner.running { _ in
                try await eventually("the store holds both rooms", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in
                        let one = try EngineProbes.ownMembership(of: first, snapshot)
                        let two = try EngineProbes.ownMembership(of: second, snapshot)
                        return one == 1 && two == 1
                    }
                }
                let afterFirst = try await fixture.send("after the loop in one", to: first)
                let afterSecond = try await fixture.send("after the loop in two", to: second)
                try await eventually("both later messages are placed", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in
                        let one = try EngineProbes.placed(afterFirst, in: first, snapshot)
                        let two = try EngineProbes.placed(afterSecond, in: second, snapshot)
                        return one && two
                    }
                }
                return try await owner.listedRooms()
            }
            await owner.release()

            // Assert
            #expect(outcome.contains(highest))
        }
    }
}

/// Reading what the server and the store showed.
extension UpgradeIntegrationTests {
    /// The `rule_id` of a push rule.
    static func ruleId(_ rule: JSONValue) -> String? {
        guard case .object(let object) = rule, case .string(let id)? = object["rule_id"] else {
            return nil
        }
        return id
    }

    /// The `rule_id` of every rule of a list.
    static func ruleIds(_ rules: [JSONValue]) -> [String] {
        rules.compactMap(ruleId)
    }

    /// The `pattern` of every condition of a rule.
    static func conditionPatterns(_ rule: JSONValue) -> [String]? {
        guard case .object(let object) = rule, case .array(let conditions)? = object["conditions"] else {
            return nil
        }
        return conditions.compactMap { condition in
            guard case .object(let fields) = condition, case .string(let pattern)? = fields["pattern"] else {
                return nil
            }
            return pattern
        }
    }
}

/// Whether a tombstone names `replacement`, whatever else the server wrote into it.
private func tombstoneNames(_ tombstone: JSONValue, _ replacement: RoomId) -> Bool {
    guard case .object(let content) = tombstone, case .string(let named)? = content["replacement_room"] else {
        return false
    }
    return named == replacement.rawValue
}

/// What the upgrade test saw.
private struct UpgradeOutcome: Sendable {
    /// How the intent ended.
    let settled: IntentSettlement
    /// What the intent kept.
    let payload: IntentPayloadLookup<RoomAdminPayload>
}

/// What the settings test saw.
private struct UpgradeSettingsOutcome: Sendable {
    /// How the upgrade intent ended.
    let settled: IntentSettlement
    /// The new room.
    let replacement: RoomId
    /// The room list at the end.
    let listed: [RoomId]
}

/// Why a test could not go on.
private enum UpgradeTestFailure: Error {
    /// The upgrade intent kept no replacement room.
    case noReplacement
}
