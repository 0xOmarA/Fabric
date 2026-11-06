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
    @Test
    func roomUpgradesBehaveAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let old = try await fixture.createRoom(name: "Plans")
            try await owner.awaitJoin(old)

            // Act
            let outcome = try await owner.running { _ in
                let upgrade = try await owner.submit(RoomAdminCommand(.upgradeRoom(old, version: "11", additionalCreators: [])), lane: .independent)
                let settled = try await owner.settledOnCommits(upgrade)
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
    /// settings where they were. tuwunel copies the tag itself when the upgrade joins the user to the new room, so the
    /// new room's tag on the server cannot tell Fabric's carry: the carry shows as the tag edit's one read of the new
    /// room's tags (its latest copy, which already holds the tag, so the edit writes nothing).
    @Test
    func upgradeShowsOneEntryCarriesTagsAndRules() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let old = try await fixture.createRoom(name: "Old Plans")
            try await fixture.tag(old, "m.favourite", order: "0.5")
            let condition: JSONValue = [["kind": "event_match", "key": "room_id", "pattern": .string(old.rawValue)]]
            try await fixture.putPushRule("override", old.rawValue, ["actions": [], "conditions": condition])
            try await fixture.putPushRule("room", old.rawValue, ["actions": ["notify"]])

            // Act
            let outcome = try await owner.running { _ in
                _ = try await owner.untilCommitted("the store holds the old room with its tag and push-rule documents") { snapshot throws(StoreFailure) -> Bool? in
                    let joined = try EngineProbes.ownMembership(of: old, snapshot) == 1
                    let tagged = try AdminOwner.roomDocument("m.tag", of: old, in: snapshot) != nil
                    let ruled = try AdminOwner.globalDocument("m.push_rules", in: snapshot) != nil
                    return joined && tagged && ruled ? true : nil
                }
                let upgrade = try await owner.submit(RoomAdminCommand(.upgradeRoom(old, version: "11", additionalCreators: [])), lane: .independent)
                let settled = try await owner.settledOnCommits(upgrade)
                let payload = try await owner.read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: upgrade, as: RoomAdminKind.self, in: snapshot) }
                guard case .found(let kept) = payload, case .upgraded(let replacement) = kept.stage else {
                    throw UpgradeTestFailure.noReplacement
                }
                let listed = try await owner.untilCommitted("the migration and its edits are done and the list shows the new room alone") {
                    snapshot throws(StoreFailure) -> [RoomId]? in
                    let migrations = try snapshot.query(LiveIntentsOfKind.live, "sync.migrateRoomSettings%").count
                    let edits = try snapshot.query(LiveIntentsOfKind.live, "sync.sharedDocumentEdit%").count
                    let listed = try AdminOwner.listedRooms(in: snapshot)
                    return migrations == 0 && edits == 0 && listed.contains(replacement) && !listed.contains(old) ? listed : nil
                }
                return UpgradeSettingsOutcome(settled: settled, replacement: replacement, listed: listed)
            }
            await owner.release()
            let tags = try await fixture.tags(of: outcome.replacement)
            let oldTags = try await fixture.tags(of: old)
            let roomRules = try await fixture.pushRules("room")
            let overrideRules = try await fixture.pushRules("override")
            let carriedTagReads = Self.requests(try await fixture.net.proxy.counters().requests, "GET", ofTagsOf: outcome.replacement)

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
            #expect(carriedTagReads == 1)
        }
    }

    /// Two rooms that name each other as their replacement do not stop sync: both are joined, a message sent into
    /// each afterwards is placed in the store, and the room list always keeps the room with the higher room ID, so a
    /// loop never hides every room of it. (The list may also still show the other room of the loop: `RoomListOrder`
    /// re-evaluates a predecessor only through the successor's `m.room.create`, which a tombstone-only loop lacks;
    /// reported to the list's owner, DC 9.8.)
    @Test
    func tombstoneLoopKeepsSyncing() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let first = try await fixture.createRoom(name: "Loop One")
            let second = try await fixture.createRoom(name: "Loop Two")
            try await fixture.sendState("m.room.tombstone", content: ["body": "moved", "replacement_room": .string(second.rawValue)], to: first)
            try await fixture.sendState("m.room.tombstone", content: ["body": "moved back", "replacement_room": .string(first.rawValue)], to: second)
            let highest = max(first, second)

            // Act
            let outcome = try await owner.running { _ in
                _ = try await owner.untilCommitted("the store holds both rooms") { snapshot throws(StoreFailure) -> Bool? in
                    let firstJoined = try EngineProbes.ownMembership(of: first, snapshot) == 1
                    let secondJoined = try EngineProbes.ownMembership(of: second, snapshot) == 1
                    return firstJoined && secondJoined ? true : nil
                }
                let afterFirst = try await fixture.send("after the loop in one", to: first)
                let afterSecond = try await fixture.send("after the loop in two", to: second)
                _ = try await owner.untilCommitted("both later messages are placed") { snapshot throws(StoreFailure) -> Bool? in
                    let firstPlaced = try EngineProbes.placed(afterFirst, in: first, snapshot)
                    let secondPlaced = try EngineProbes.placed(afterSecond, in: second, snapshot)
                    return firstPlaced && secondPlaced ? true : nil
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

    /// How many requests of `method` the proxy forwarded to `room`'s tags (`/user/{userId}/rooms/{roomId}/tags`, the
    /// IDs percent-encoded in the path): the counters' keys name the room by its opaque part, which needs no encoding.
    static func requests(_ counts: [String: Int], _ method: String, ofTagsOf room: RoomId) -> Int {
        let opaque = room.rawValue.dropFirst().prefix { $0 != ":" }
        return counts.filter { $0.key.hasPrefix("\(method) /_matrix/client/v3/user/") && $0.key.hasSuffix("/tags") && $0.key.contains("/rooms/%21\(opaque)%3A") }
            .values.reduce(0, +)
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
