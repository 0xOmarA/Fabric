import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The loop has no terminal state while the session is valid (DC 6.3 failure table, 6.9; backbone 2.7; C16) and its
/// spill file stays bounded across crashes (backbone 2.1; attack R3-PERFORMANCE-09). Counterparts: tuwunel behind
/// the fault proxy, a small APFS disk image filled to its last byte, and `SIGSTOP` of the server process.
@Suite(.scratchDirectory)
struct SyncEngineRecoveryTests {
    /// C16: one engine runs through a black-holed long poll (ended by a wake's network epoch), an HTML 500, a full
    /// disk under its store (the last free blocks taken too, and a 1.5 MB response that outgrows the write-ahead
    /// log the store already has) and a suspended server; after each fault the next message Alice sends reaches the store,
    /// and the loop never exits.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func syncRecoversFromHangHtml500DiskFullAndSuspension() async throws {
        let disk = try DiskImage.create(in: try TestScratch.newFolder(named: "volume"))
        defer { disk.detach() }
        try await EngineFixture.with(suite: "w61-recovery", spill: .memoryOnlyUnder(disk.mountPoint.appending(path: "fabric", directoryHint: .isDirectory))) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Recovery")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let observer = RecordingSyncObserver()
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(observer: observer, time: .system), stop: stop)
            let sync = ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present)

            // Act
            try await fixture.net.proxy.addRule(sync, .blackHole, times: 1)
            try await eventually("the proxy swallows a request", timeout: .seconds(45)) { try await fixture.net.proxy.pending().blackHoles == 1 }
            try await fixture.net.observe(.wake)
            let afterHang = try await fixture.send("after the hang", to: room)
            try await RecoveryWait.placed(afterHang, in: room, owner: owner)
            try await fixture.net.proxy.addRule(sync, .replace(ReplacementResponse(status: 500, body: .text("<html>500</html>"), contentType: "text/html"), forward: .never), times: 1)
            try await fixture.send("wakes the long poll", to: room)
            try await eventually("the 500 makes the engine back off", timeout: .seconds(45)) { observer.activities.contains(.backingOff(.failure(.serverTransient))) }
            let afterError = try await fixture.send("after the 500", to: room)
            try await RecoveryWait.placed(afterError, in: room, owner: owner)
            try disk.exhaustSpace()
            let slack = try DiskSlack.fill(disk.mountPoint)
            var duringFull = try await fixture.send("while the disk is full", to: room)
            for index in 0..<24 {
                duringFull = try await fixture.send(String(repeating: "f", count: 60_000) + " \(index)", to: room)
            }
            try await eventually("the full disk blocks the engine", timeout: .seconds(45)) { observer.activities.contains(.blocked(.storage(.full))) }
            try FileManager.default.removeItem(at: slack)
            try disk.releaseSpace()
            try await RecoveryWait.placed(duringFull, in: room, owner: owner)
            fixture.net.instance.process.send(.stop)
            try await Task.sleep(for: .seconds(3))
            fixture.net.instance.process.send(.resume)
            let afterSuspension = try await fixture.send("after the suspension", to: room)
            try await RecoveryWait.placed(afterSuspension, in: room, owner: owner)
            stop.request(.terminating)
            let reason = try await task.value

            // Assert
            #expect(reason == .terminating)
            #expect(observer.activities.contains(.backingOff(.failure(.serverTransient))))
            #expect(observer.activities.contains(.blocked(.storage(.full))))
            await owner.release()
        }
    }

    /// R3-PERFORMANCE-09, single-process variant: a response of more than 4 MiB spills to `staging/spill/sync.json`;
    /// fifty times the engine crashes while parsing it (an armed `sync.afterParse`) and is rebuilt over a fresh lease
    /// from the lease acquirer. Every acquisition finds the spill folder empty, at most `sync.json` exists after each
    /// crash, and once the crashes stop the final message is applied; the stop that ends that run may cut the response
    /// before its final unit and leave its `sync.json`, which the next acquisition removes. The system variant, which kills the host process, is W10.3's.
    @Test(.engineGate(.exclusive), .reservedServerSlots(1), .timeLimit(.minutes(10)))
    func spillDirectoryHoldsOneFilePerReaderAcrossFiftyEngineCrashes() async throws {
        try await EngineFixture.with(suite: "w61-spill", spill: .accounts, gate: .exclusive) { fixture in
            // Arrange
            var owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            var rooms: [RoomId] = []
            for index in 0..<4 {
                rooms.append(try await fixture.createRoom(name: "Spill \(index)"))
            }
            var last: EventId?
            for room in rooms {
                for index in 0..<20 {
                    last = try await fixture.send(String(repeating: "s", count: 60_000) + " \(index)", to: room)
                }
            }
            let finalEvent = try #require(last)
            let finalRoom = try #require(rooms.last)
            let spill = fixture.store.paths.spill
            var emptyAtAcquisition: [Bool] = []
            var filesAfterCrash: [[String]] = []

            // Act
            for _ in 0..<50 {
                await owner.release()
                owner = try await fixture.acquire()
                emptyAtAcquisition.append(SpillFolder.entries(spill).isEmpty)
                try await SpillCrash.crashWhileParsing(owner)
                filesAfterCrash.append(SpillFolder.entries(spill))
            }
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(finalEvent, in: finalRoom, snapshot) }
            let filesAfterApply = SpillFolder.entries(spill)
            await owner.release()
            owner = try await fixture.acquire()
            let filesAtLastAcquisition = SpillFolder.entries(spill)

            // Assert
            #expect(!emptyAtAcquisition.contains(false))
            #expect(filesAfterCrash.allSatisfy { $0.isEmpty || $0 == ["sync.json"] })
            #expect(filesAfterCrash.contains(["sync.json"]))
            #expect(filesAfterApply.isEmpty || filesAfterApply == ["sync.json"])
            #expect(filesAtLastAcquisition.isEmpty)
            await owner.release()
        }
    }
}

/// Waits of the recovery test.
enum RecoveryWait {
    /// Waits until `event` is placed in `room`.
    static func placed(_ event: EventId, in room: RoomId, owner: EngineOwner) async throws {
        try await eventually("the message reaches the store", timeout: .seconds(90)) {
            try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
        }
    }
}

/// The spill folder's contents.
enum SpillFolder {
    /// The names in `folder`, sorted (none when it does not exist).
    static func entries(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }
}

/// One crash of the spill test.
enum SpillCrash {
    /// Runs an engine with `sync.afterParse` armed to fail until the point fired, then stops it.
    static func crashWhileParsing(_ owner: EngineOwner) async throws {
        let observer = RecordingSyncObserver()
        let stop = SyncStopSwitch()
        CrashPoints.arm(CrashPointRule(name: "sync.afterParse", index: .any, action: .fail))
        let task = owner.start(owner.parts(observer: observer, time: .system), stop: stop)
        do {
            try await eventually("the engine crashes while parsing", timeout: .seconds(60)) {
                observer.activities.contains(.backingOff(.failure(.localFault)))
            }
        } catch {
            CrashPoints.disarm(name: "sync.afterParse")
            stop.request(.terminating)
            _ = try? await task.value
            throw error
        }
        CrashPoints.disarm(name: "sync.afterParse")
        stop.request(.terminating)
        _ = try await task.value
    }
}

/// The free blocks the harness's 256 KiB ballast chunks leave on a full volume.
enum DiskSlack {
    /// Fills the rest of `volume` with 4 KiB writes to a second ballast file and returns it.
    static func fill(_ volume: URL) throws -> URL {
        let file = volume.appending(path: ".slack", directoryHint: .notDirectory)
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let chunk = Data(count: 4_096)
        while (try? handle.write(contentsOf: chunk)) != nil {}
        return file
    }
}
