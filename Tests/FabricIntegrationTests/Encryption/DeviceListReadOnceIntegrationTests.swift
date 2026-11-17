import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// How often a person's devices are read (EI 1.14), against tuwunel and nio, on the owner's report of 2026-11-17 06:01:
/// one person's events arriving in many shared rooms, each in its own sync, made the app read that person's device list
/// once per event with the same answer. A list is read again only when something says it may have changed.
@Suite(.scratchDirectory)
struct DeviceListReadOnceIntegrationTests {
    /// The rooms bob shares with alice.
    static let rooms = 4

    /// Bob shares four encrypted rooms with alice. He sends a message in each, then changes his display name, which
    /// reaches every room as a membership event; alice's device syncs after each, as a running app does. His devices
    /// never change, so his list is read at most once for all of it; and alice's own message, coming back through sync,
    /// reads no list at all.
    @Test
    func oneMembersEventsInManyRoomsReadTheirDevicesAtMostOnce() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            var rooms: [RoomId] = []
            for _ in 0..<Self.rooms {
                rooms.append(try await scenario.encryptedRoom(createdBy: nio))
            }
            let device = scenario.device
            try await device.settle()

            let counts = try await device.withEngine { engine in
                try await Self.syncUntilQuiet(scenario)
                let atRest = try await Self.queries(scenario)

                // Act
                for room in rooms {
                    _ = try await nio.sendText("hello from bob", to: room)
                    try await device.sync()
                    try await scenario.settle()
                }
                let afterMessages = try await Self.queries(scenario)
                let path = "/_matrix/client/v3/profile/\(bob.userID.rawValue)/displayname"
                _ = try await scenario.server.request(
                    RawAdminRequest(method: .put, path: path, body: ["displayname": "Bob B"]), as: bob
                ).requiring(status: 200..<300, path: path)
                for _ in 0..<Self.rooms {
                    try await device.sync()
                    try await scenario.settle()
                }
                let afterProfile = try await Self.queries(scenario)
                _ = try await SendDriver(device: device, engine: engine).send(try .text("from alice"), to: rooms[0]).sent()
                let afterOwnSend = try await Self.queries(scenario)
                try await device.sync()
                try await scenario.settle()
                let afterEcho = try await Self.queries(scenario)
                return [atRest, afterMessages, afterProfile, afterOwnSend, afterEcho]
            }

            // Assert
            await nio.stop()
            #expect(counts[2] - counts[0] <= 1, "bob's list read \(counts[2] - counts[0]) times: \(counts)")
            #expect(counts[1] == counts[0], "messages read bob's list: \(counts)")
            #expect(counts[4] == counts[3], "the own message's echo read a list: \(counts)")
        }
    }

    /// The owner's minute, as his server served it: a sync that carries one of bob's membership events names him in
    /// `device_lists.changed` (here the fault proxy adds him, as his server did for each display name change), while his
    /// devices never change. His messages name him nowhere and read nothing. Four name changes, each in its own sync
    /// within the minute after his list was read, read it no more; once the server's clock is a minute past that answer,
    /// the next sync reads it, once, for all of them, though it names him no longer. A sync that names him with no
    /// membership event of his (a device added, removed or signed) reads his list at once; a send that needs a list held
    /// back reads it at once; and alice's own message coming back through sync reads none.
    @Test
    func membershipEventsNamingOnePersonInEverySyncReadTheirDevicesOnceAMinute() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            try await scenario.proxy.setServerTime(age: .asServed, date: .fromVirtualClock)
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            var rooms: [RoomId] = []
            for _ in 0..<Self.rooms {
                rooms.append(try await scenario.encryptedRoom(createdBy: nio))
            }
            let device = scenario.device
            try await device.settle()
            let naming = { () async throws -> Void in
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$"),
                    .rewrite([.appendCreating(path: "device_lists/changed", values: [.string(bob.userID.rawValue)])]))
            }
            let rename = { (name: String) async throws -> Void in
                let path = "/_matrix/client/v3/profile/\(bob.userID.rawValue)/displayname"
                _ = try await scenario.server.request(RawAdminRequest(method: .put, path: path, body: ["displayname": .string(name)]), as: bob)
                    .requiring(status: 200..<300, path: path)
                try await device.sync()
                try await scenario.settle()
            }

            let counts = try await device.withEngine { engine in
                try await Self.syncUntilQuiet(scenario)
                let atRest = try await Self.queries(scenario)

                // Act
                for room in rooms {
                    _ = try await nio.sendText("hello from bob", to: room)
                    try await device.sync()
                    try await scenario.settle()
                }
                let afterMessages = try await Self.queries(scenario)
                try await naming()
                for number in 1...4 {
                    try await rename("Bob \(number)")
                }
                let withinTheMinute = try await Self.queries(scenario)
                try await scenario.proxy.clearRules()
                try await scenario.proxy.advanceClock(by: .seconds(61))
                try await device.sync()
                try await scenario.settle()
                let pastTheMinute = try await Self.queries(scenario)
                try await naming()
                try await device.sync()
                try await scenario.settle()
                let deviceChange = try await Self.queries(scenario)
                try await rename("Bob 5")
                let heldAgain = try await Self.queries(scenario)
                try await scenario.proxy.clearRules()
                _ = try await SendDriver(device: device, engine: engine).send(try .text("from alice"), to: rooms[0]).sent()
                let afterOwnSend = try await Self.queries(scenario)
                try await device.sync()
                try await scenario.settle()
                let afterEcho = try await Self.queries(scenario)
                return [atRest, afterMessages, withinTheMinute, pastTheMinute, deviceChange, heldAgain, afterOwnSend, afterEcho]
            }

            // Assert
            await nio.stop()
            #expect(counts[1] == counts[0], "bob's messages read his list: \(counts)")
            #expect(counts[2] == counts[1], "his name changes within the minute read his list: \(counts)")
            #expect(counts[3] == counts[2] + 1, "past the minute, one read for every mark: \(counts)")
            #expect(counts[4] == counts[3] + 1, "a sync naming him with no membership event was not read at once: \(counts)")
            #expect(counts[5] == counts[4], "a name change within the minute read his list: \(counts)")
            #expect(counts[6] == counts[5] + 1, "the send did not read the list it needed at once: \(counts)")
            #expect(counts[7] == counts[6], "the own message's echo read a list: \(counts)")
        }
    }

    /// Alice's `/keys/query` requests so far, as the proxy saw them.
    private static func queries(_ scenario: EncryptionScenario) async throws -> Int {
        try await scenario.proxy.log().filter { $0.path.hasSuffix("/keys/query") }.count
    }

    /// Syncs alice's device and lets the engine run until a sync brings nothing that makes it query again.
    private static func syncUntilQuiet(_ scenario: EncryptionScenario) async throws {
        var last = -1
        for _ in 0..<5 {
            try await scenario.device.sync()
            try await scenario.settle()
            let now = try await queries(scenario)
            if now == last {
                return
            }
            last = now
        }
    }
}
