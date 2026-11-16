import AppKit
import CryptoKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// An older copy of Fabric opened after a newer one changed the account's store (U-B-1): it changes nothing on the Mac.
/// It never asks Service Management for anything, so the background part registered stays the newer copy's; it opens no
/// store and writes no file; the window says "This is an older version of Fabric. Your account was opened by a newer
/// one. Open the newer Fabric." with Quit, and Quit ends the app at once.
@MainActor
@Suite(.scratchDirectory)
struct OlderCopyLaunchTests {
    /// The newer copy's background part is registered (the item reads `enabled`, the stamp names that copy) and the
    /// account store holds `e2ee` one version past this build's.
    @Test func anOlderCopyChangesNothingAndAsksToBeQuit() async throws {
        // Arrange
        let launchd = HeldRegistration(status: .enabled)
        let own = RegistrationStamp(build: BuildStamp(bytes: [1, 2, 1]), path: BundlePath(stored: "/Users/someone/Desktop/Fabric 6.app"))
        let scene = try AppScene(registration: .reconcile(launchd, own: own))
        let account = try await scene.signIn()
        try Self.execute(
            "UPDATE schema_module SET version = \(E2EEModule.currentVersion.value + 1) WHERE module = 'e2ee'",
            on: StoreLocation(root: scene.paths, account: account.key).paths.store)
        let before = try Self.digests(of: scene.paths.root)
        let composition = scene.composition()
        let delegate = AppDelegate(composition: composition, events: AppEvents())

        // Act
        let run = scene.launch(composition)
        await scene.settle { composition.phase != .launching }
        let after = try Self.digests(of: scene.paths.root)
        let phase = composition.phase
        let opened = composition.process != nil
        let calls = launchd.calls
        let page = composition.window?.storePage
        page?.primary?.performClick(nil)
        let reply = delegate.applicationShouldTerminate(NSApplication.shared)
        let end = await scene.quit(composition, run: run)
        launchd.release()

        // Assert
        #expect(end == .notComposed)
        #expect(phase == .failed)
        #expect(!opened)
        #expect(calls == [])
        #expect(after == before, "changed: \(Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted())")
        #expect(page?.sentenceLabels.map(\.stringValue) == ["This is an older version of Fabric. Your account was opened by a newer one. Open the newer Fabric."])
        #expect(page?.primary?.title == "Quit")
        #expect(page?.secondary == nil)
        #expect(scene.activations.quitRequests == 1)
        #expect(reply == .terminateNow)
    }

    /// Runs `sql` on a connection of its own to the database at `url`, as a newer copy's writer left it.
    private static func execute(_ sql: String, on url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute(sql)
    }

    /// Every file under `folder` with the SHA-256 of its bytes, by path relative to the folder; a WAL database's `-shm` index
    /// is left out: every reader moves its read marks, and it holds no data (SQLite rebuilds it from the database and the log).
    private static func digests(of folder: URL) throws -> [String: String] {
        var digests: [String: String] = [:]
        let base = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return digests
        }
        for case let url as URL in walk where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true && !url.lastPathComponent.hasSuffix("-shm") {
            let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
            digests[String(path.dropFirst(base.count))] = SHA256.hash(data: try Data(contentsOf: url)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        }
        return digests
    }
}
