import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The rollback markers live in one account-data entry for the whole account, `app.fabric.rollback_markers`, a map
/// from device ID to marker (EI 1.7, `RollbackMarkerDocument`), against tuwunel through the fault proxy. Every check
/// reads the server directly with alice's raw token (an initial `/sync`'s global account data, the documents
/// themselves, `whoami`), never through Fabric.
@Suite(.scratchDirectory)
struct SharedMarkerIntegrationTests {
    /// Signing in and confirming the gate leaves exactly one marker entry on the account, holding this device's key
    /// alone, and no per-device entry.
    @Test func signInLeavesOneEntryWithThisDevicesKey() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let legacyType = "app.fabric.rollback_marker.\(scenario.alice.deviceID.rawValue)"

            // Act
            let types = try await scenario.markerTypes()
            let document = try #require(try await scenario.markerDocument())
            let legacy = try await scenario.server.request(
                RawAdminRequest(
                    method: .get,
                    path: "/_matrix/client/v3/user/\(scenario.alice.userID.rawValue)/account_data/\(legacyType)"),
                as: scenario.alice)

            // Assert
            #expect(types == [RollbackMarkerDocument.type])
            #expect(RollbackMarkerDocument.devices(in: document) == [scenario.alice.deviceID.rawValue])
            #expect(legacy.status == 404)
        }
    }

    /// A second device's sign-in adds its key to the same entry: still one marker entry on the account, now with
    /// both keys. When that device signs out, its key is removed before its session ends and the first device's key
    /// stays.
    @Test func secondDeviceSharesTheEntryAndSignOutRemovesItsKey() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let second = try await GateSecondDevice.start(in: scenario)
            let ids = [scenario.alice.deviceID.rawValue, second.device.own.device.rawValue]

            // Act
            _ = try await second.device.acquireAndRun()
            let typesWithBoth = try await scenario.markerTypes()
            let withBoth = try #require(try await scenario.markerDocument())
            await second.device.release()
            let answer = await ServerLogoutRequest(sender: second.coordinator).end(
                PendingLogoutRecord(homeserver: second.homeserver, session: .legacy(second.token)), trace: TraceID.random())
            let afterSignOut = try #require(try await scenario.markerDocument())
            let whoami = try await scenario.server.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"),
                as: TestAccount(userID: scenario.alice.userID, deviceID: second.device.own.device, accessToken: second.token.revealForAuthorizationHeader(), password: ""))
            await second.close()

            // Assert
            #expect(typesWithBoth == [RollbackMarkerDocument.type])
            #expect(Set(RollbackMarkerDocument.devices(in: withBoth)) == Set(ids))
            #expect(answer == .ended)
            #expect(RollbackMarkerDocument.devices(in: afterSignOut) == [scenario.alice.deviceID.rawValue])
            #expect(whoami.status == 401)
            #expect(try await scenario.markerTypes() == [RollbackMarkerDocument.type])
        }
    }

    /// A device that disappeared without removing its key (its session ended elsewhere) loses it at the next write of
    /// any other device: the first device's next confirmation drops it.
    @Test func keyOfADeviceThatNoLongerExistsIsDroppedAtTheNextWrite() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let second = try await GateSecondDevice.start(in: scenario)
            _ = try await second.device.acquireAndRun()
            await second.device.release()
            _ = try await scenario.server.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/logout", body: .object(JSONObject())),
                as: TestAccount(userID: scenario.alice.userID, deviceID: second.device.own.device, accessToken: second.token.revealForAuthorizationHeader(), password: ""))
            await second.close()
            let before = try #require(try await scenario.markerDocument())

            // Act
            await scenario.device.release()
            scenario.device.host.reboot()
            _ = try await scenario.device.acquireAndRun()

            // Assert
            let after = try #require(try await scenario.markerDocument())
            #expect(RollbackMarkerDocument.devices(in: before).count == 2)
            #expect(RollbackMarkerDocument.devices(in: after) == [scenario.alice.deviceID.rawValue])
            #expect(try await scenario.device.owner.binding().gate == .confirmed)
        }
    }

    /// Account data has no compare-and-set: the first device's write (its watermark moved since its last marker, as a
    /// peer claimed one-time keys and it uploaded replacements) merges onto a copy the server read before the second
    /// device's first write (the proxy holds that answer until the second device is done), so it drops the second
    /// device's key, and the first device's read-back cannot tell.
    /// The second device repairs it when sync shows it the copy without its key: its confirmation runs again and merges
    /// its key back onto the latest copy, keeping the first device's newer entry.
    @Test func concurrentWriteThatDropsAKeyIsRepairedByThatDevicesNextSync() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let carol = try await scenario.register("carol")
            try await scenario.claimAliceKeys(5, as: carol)
            try await scenario.sync()
            try await scenario.device.owner.settle()
            let second = try await GateSecondDevice.start(in: scenario)
            let firstRead = ProxyMatch(method: .get, path: "/account_data/app\\.fabric\\.rollback_markers$", token: scenario.alice.accessToken)
            try await scenario.proxy.addRule(firstRead, .hold(name: "first-read", until: .release), times: 1)
            await scenario.device.release()
            scenario.device.host.reboot()
            guard case .owned(.bootSessionChanged(let change)) = try await scenario.device.acquire() else {
                Issue.record("expected a boot-session change")
                await second.close()
                return
            }
            let confirmation = try #require(change.confirmation.intent)
            let owner = try scenario.device.owner
            let first = Task { try await owner.outcome(of: confirmation) }
            _ = try await scenario.proxy.awaitParked(.exactly(1))

            // Act
            _ = try await second.device.acquireAndRun()
            let withSecond = try #require(try await scenario.markerDocument())
            _ = try await scenario.proxy.release(name: "first-read")
            _ = try await first.value
            let dropped = try #require(try await scenario.markerDocument())
            let firstEntry = RollbackMarkerDocument.entry(of: scenario.alice.deviceID.rawValue, in: dropped)
            let secondOwner = try second.device.owner
            let gate = secondOwner.gate
            let repair = try await secondOwner.write { txn throws(StoreFailure) in try gate.syncedMarkers(dropped, in: &txn) }
            _ = try await secondOwner.outcome(of: try #require(repair))
            let repaired = try #require(try await scenario.markerDocument())
            await second.close()

            // Assert
            let secondID = second.device.own.device.rawValue
            #expect(Set(RollbackMarkerDocument.devices(in: withSecond)) == [scenario.alice.deviceID.rawValue, secondID])
            #expect(RollbackMarkerDocument.devices(in: dropped) == [scenario.alice.deviceID.rawValue])
            #expect(Set(RollbackMarkerDocument.devices(in: repaired)) == [scenario.alice.deviceID.rawValue, secondID])
            #expect(RollbackMarkerDocument.entry(of: scenario.alice.deviceID.rawValue, in: repaired) == firstEntry)
            #expect(try await scenario.device.owner.binding().gate == .confirmed)
        }
    }
}

extension GateScenario {
    /// The global account-data types of alice's account that belong to the rollback markers, from an initial `/sync`
    /// of her raw token that asks for no rooms.
    func markerTypes() async throws -> [String] {
        let response = try await server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["filter": #"{"room":{"rooms":[]},"presence":{"types":[]}}"#]),
            as: alice
        ).requiring(status: 200..<300, path: "sync").document().root
        let events = try response.member("account_data").member("events").elements()
        return try events.map { try $0.decode(String.self, at: "type") }.filter { $0.hasPrefix("app.fabric.rollback_marker") }.sorted()
    }
}
