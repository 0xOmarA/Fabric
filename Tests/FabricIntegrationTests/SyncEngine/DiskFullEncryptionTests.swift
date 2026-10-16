import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// A full disk never makes an encrypted room read as unencrypted (C26; DC 2.3, 9.4; backbone 5.2): a commit that
/// fails for want of space writes nothing, and "encryption unknown" is a missing `room_encryption` row, never the
/// `unencrypted` state, which only a complete snapshot or the state endpoint can confirm. Counterparts: tuwunel behind
/// the fault proxy, its `/state` as the oracle, and a 64 MB APFS disk image filled to its last byte under the store.
@Suite(.scratchDirectory)
struct DiskFullEncryptionTests {
    /// C26: Alice's store lives on a 64 MB disk image. An encrypted room (`m.room.encryption` in its initial state) is
    /// created with 24 messages of 60 kB while her engine is stopped, the image is filled to its last byte, and the
    /// engine starts, so the join batch carrying `m.room.encryption` and 24 more large messages arrive on a full
    /// disk. While the engine is `blocked(.storage(.full))` the room's encryption, as DC's room facts give it to EI's
    /// send decision, reads `unknown` or `encrypted`, and no snapshot taken after any commit of the run reads
    /// `unencrypted`; once space is released the room reads `encrypted` with the algorithm tuwunel's `/state` holds.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func diskFullNeverShowsUnencryptedForEncryptedRoom() async throws {
        let disk = try DiskImage.create(in: try TestScratch.newFolder(named: "volume"))
        defer { disk.detach() }
        try await EngineFixture.with(suite: "c26-disk-full", spill: .memoryOnlyUnder(disk.mountPoint.appending(path: "fabric", directoryHint: .isDirectory))) {
            fixture in
            // Arrange
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let room = try await fixture.createRoom(name: "Sealed", encrypted: true)
            for index in 0..<24 {
                try await fixture.send(String(repeating: "e", count: 60_000) + " \(index)", to: room)
            }
            let watch = EncryptionWatch.start(room: room, owner: owner)
            let observer = RecordingSyncObserver()
            let stop = SyncStopSwitch()
            try disk.exhaustSpace()
            let slack = try DiskSlack.fill(disk.mountPoint)

            // Act
            let task = owner.start(owner.parts(observer: observer, time: .system), stop: stop)
            var last = try await fixture.send("after the join", to: room)
            for index in 0..<24 {
                last = try await fixture.send(String(repeating: "l", count: 60_000) + " \(index)", to: room)
            }
            try await eventually("the full disk blocks the engine", timeout: .seconds(60)) { observer.activities.contains(.blocked(.storage(.full))) }
            let whileBlocked = try await EncryptionWatch.reading(of: room, owner: owner)
            try FileManager.default.removeItem(at: slack)
            try disk.releaseSpace()
            try await RecoveryWait.placed(last, in: room, owner: owner)
            let afterRelease = try await EncryptionWatch.reading(of: room, owner: owner)
            stop.request(.terminating)
            let reason = try await task.value
            let observed = await watch.finish()
            let server = try await Self.serverAlgorithm(of: room, fixture: fixture)

            // Assert
            #expect(reason == .terminating)
            #expect(observer.activities.contains(.blocked(.storage(.full))))
            #expect(whileBlocked == .unknown || whileBlocked == .encrypted(server))
            #expect(observed.contains(.read(.encrypted(server))))
            #expect(!observed.contains(.read(.unencrypted)))
            #expect(afterRelease == .encrypted(server))
            await owner.release()
        }
    }

    /// The algorithm of the room's `m.room.encryption` on tuwunel (`GET /rooms/{roomId}/state/m.room.encryption`).
    private static func serverAlgorithm(of room: RoomId, fixture: EngineFixture) async throws -> String {
        let response = try await fixture.net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/"), as: fixture.net.alice
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root.decode(String.self, at: "algorithm")
    }
}

/// A room's encryption as DC's room facts read it, without the evidence the store keeps beside it.
enum EncryptionReading: Sendable, Hashable {
    /// No row: nothing authoritative seen yet.
    case unknown
    /// Confirmed plaintext.
    case unencrypted
    /// Encrypted with this algorithm (its wire value).
    case encrypted(String)

    /// The reading of a stored state.
    init(_ encryption: FabricSync.RoomEncryption) {
        switch encryption {
        case .unknown: self = .unknown
        case .unencrypted: self = .unencrypted
        case .encrypted(let settings, _): self = .encrypted(settings.algorithm.wireValue)
        }
    }
}

/// Reads a room's encryption on a snapshot after every commit the owner's writer publishes, so a commit that left
/// the room reading `unencrypted`, even briefly, is seen; a snapshot that cannot be read is kept as such.
final class EncryptionWatch: Sendable {
    /// Every reading, in order.
    private let readings: WatchReadings
    /// The task that reads after each commit.
    private let reader: Task<Void, Never>

    /// A watch whose `reader` appends to `readings`.
    private init(readings: WatchReadings, reader: Task<Void, Never>) {
        self.readings = readings
        self.reader = reader
    }

    /// Starts reading `room` after each commit of `owner`'s writer.
    static func start(room: RoomId, owner: EngineOwner) -> EncryptionWatch {
        let readings = WatchReadings()
        let subscription = owner.feed.subscribeToEveryCommit()
        let reader = Task {
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                do {
                    readings.append(.read(try await reading(of: room, owner: owner)))
                } catch {
                    readings.append(.failed(String(describing: error)))
                }
            }
        }
        return EncryptionWatch(readings: readings, reader: reader)
    }

    /// The room's encryption on one snapshot.
    static func reading(of room: RoomId, owner: EngineOwner) async throws -> EncryptionReading {
        let facts = RoomFacts(account: owner.fixture.alice)
        return EncryptionReading(try await owner.read { snapshot throws(StoreFailure) in try facts.encryption(of: room, in: snapshot) })
    }

    /// Stops reading and returns every snapshot taken.
    func finish() async -> [WatchedSnapshot] {
        reader.cancel()
        await reader.value
        return readings.all
    }
}

/// One snapshot the watch took after a commit.
enum WatchedSnapshot: Sendable, Hashable {
    /// The room's encryption in it.
    case read(EncryptionReading)
    /// The snapshot could not be read; the error's description.
    case failed(String)
}

/// The snapshots a watch has taken.
final class WatchReadings: Sendable {
    /// Every snapshot, in order.
    private let snapshots = Mutex<[WatchedSnapshot]>([])

    /// None yet.
    init() {}

    /// Keeps `snapshot`.
    func append(_ snapshot: WatchedSnapshot) {
        snapshots.withLock { $0.append(snapshot) }
    }

    /// Every snapshot so far.
    var all: [WatchedSnapshot] {
        snapshots.withLock { $0 }
    }
}
