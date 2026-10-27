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
