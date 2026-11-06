import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The backup upload job against tuwunel (C72, C73; EI 1.27): chunks of a bounded number of sessions, recorded only
/// after the server accepted them, resumable after a kill, and never a version created by Fabric. The job uploads two
/// sessions per chunk (`BackupUploadLimits`), so ten sessions cross every chunk boundary; `BatchLimitTests` pins the
/// production chunk of 100.
@Suite(.scratchDirectory)
struct BackupUploadIntegrationTests {
    /// Two sessions per upload chunk.
    private static let uploadLimits = BackupUploadLimits(sessionsPerChunk: 2)

    /// Ten sessions upload in chunks of two; the third chunk's response is swallowed as by a kill between its
    /// `PUT` and its recording transaction, and the job is started again as the next process would. Only that
    /// chunk is sent again: the two chunks recorded before the kill are never sent again, the server ends with
    /// exactly the ten keys, and nothing is left eligible. Level L1 (tuwunel stores the keys).
    @Test
    func killAtHalfUploadResumesWithoutReupload() async throws {
        try await BackupScenario.with(uploadLimits: Self.uploadLimits) { scenario in
            // Arrange
            let key = try BackupPrivateKey.generate()
            _ = try await scenario.createVersion(for: key, as: scenario.alice)
            try await scenario.readVersion()
            _ = try await scenario.adopt(key)
            let room = try RoomId("!backup:example.org")
            let planted = try await SessionSeeds.plant(10, in: room, on: scenario.device)
            scenario.sender.hold(.putRoomKeys, ordinal: 3)
            let killed = Task { try await scenario.device.drainJobs() }
            var held = scenario.sender.held.makeAsyncIterator()
            _ = await held.next()
            killed.cancel()
            _ = await killed.result

            // Act
            try await scenario.device.drainJobs()

            // Assert
            let chunks = try scenario.sender.bodies(.putRoomKeys).map(UploadedSessions.ids(in:))
            let counted = Dictionary(chunks.flatMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
            let server = try await scenario.serverVersion(of: scenario.alice)
            #expect(chunks.map(\.count) == [2, 2, 2, 2, 2, 2])
            #expect(chunks[2] == chunks[3])
            #expect(chunks.prefix(2).joined().allSatisfy { counted[$0] == 1 })
            #expect(Set(counted.keys) == Set(planted))
            #expect(counted.values.filter { $0 == 2 }.count == 2)
            #expect(server.count == 10)
            #expect(try await scenario.device.eligibleCount() == 0)
        }
    }

    /// Fabric uploads to version V1; another client creates V2, so the next upload is answered with
    /// `M_WRONG_ROOM_KEYS_VERSION`. Fabric reads the version again, records V2 with a new generation (every
    /// session eligible again) and, holding no key for V2, pauses: it never creates a version and never uploads
    /// to V2. Level L1 (tuwunel answers the wrong version).
    @Test
    func wrongRoomKeysVersionNeverCreates() async throws {
        try await BackupScenario.with(uploadLimits: Self.uploadLimits) { scenario in
            // Arrange
            let key = try BackupPrivateKey.generate()
            let first = try await scenario.createVersion(for: key, as: scenario.alice)
            try await scenario.readVersion()
            _ = try await scenario.adopt(key)
            let room = try RoomId("!wrong:example.org")
            try await SessionSeeds.plant(3, in: room, on: scenario.device)
            try await scenario.device.drainJobs()
            let generationBefore = try await scenario.device.backupState().generation
            let second = try await scenario.createVersion(for: try BackupPrivateKey.generate(), as: scenario.alice)
            try await SessionSeeds.plant(2, in: room, on: scenario.device)

            // Act
            try await scenario.device.drainJobs()
            try await scenario.device.settle()
            try await scenario.device.drainJobs()

            // Assert
            let state = try await scenario.device.backupState()
            let counters = try await scenario.proxy.counters().requests
            let server = try await scenario.serverVersion(of: scenario.alice)
            #expect(first != second)
            #expect(counters["POST /_matrix/client/v3/room_keys/version", default: 0] == 0)
            #expect(scenario.sender.count(.putRoomKeys) == 3)
            #expect(state.known?.version.rawValue == second)
            #expect(state.trust == .untrusted)
            #expect(state.generation > generationBefore)
            #expect(try await scenario.device.eligibleCount() == 5)
            #expect(server == ServerBackup(version: second, count: 0))
        }
    }
}

/// The session IDs a `PUT /room_keys/keys` body carries.
enum UploadedSessions {
    /// The IDs in `body`, sorted.
    static func ids(in body: [UInt8]) throws -> [String] {
        let rooms = try JSONDocument.parse(body).root.member("rooms")
        return try rooms.members().flatMap { room in try room.value.member("sessions").members().map(\.key.rawValue) }.sorted()
    }
}
