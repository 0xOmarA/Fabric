import FabricAccount
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The owner's first transaction seals the history-bundle files an upgraded store holds clear (A4, EI 1.30): an account
/// whose store has a bundle written before `e2ee` version 15 is owned once by the app's runtime, and afterwards the key is
/// no longer on disk.
@Suite(.scratchDirectory)
struct FirstOwnershipSealsBundlesTests {
    /// A clear bundle file planted as an earlier build left it is sealed by the first ownership, and nothing else of the
    /// row changes.
    @Test func theFirstOwnershipSealsAClearBundleFile() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let account = try await unit.signIn()
        let fileHex = HistoryBundleSealingTests.file.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        let roomId = try RoomId("!history:fabric.test")
        let alice = try UserId("@alice:fabric.test")
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            _ = try txn.intern(roomId)
            _ = try txn.intern(alice)
        }
        let path = StoreLocation(root: unit.paths, account: account.key).paths.store
        let room = try RawFile.integer("SELECT room_nid FROM room_ref WHERE room_id = '!history:fabric.test'", on: path)
        let inviter = try RawFile.integer("SELECT user_nid FROM user_ref WHERE user_id = '@alice:fabric.test'", on: path)
        try RawFile.execute(
            "INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state, file_form) VALUES (\(room), \(inviter), x'\(fileHex)', 1, 1, 1)",
            on: path)
        let keySQL = "SELECT instr(file, x'\(HistoryBundleSealingTests.keyHex)') FROM pending_bundle"
        let clearBefore = try RawFile.integer(keySQL, on: path)

        // Act
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(clearBefore > 0)
        #expect(try RawFile.integer(keySQL, on: path) == 0)
        #expect(try RawFile.integer("SELECT file_form FROM pending_bundle", on: path) == 2)
        #expect(try RawFile.integer("SELECT state FROM pending_bundle", on: path) == 1)
    }
}
