import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The owner's spill files after the logout journal's wipe retired the account directory (backbone 2.1, 3.1; EI 1.11;
/// CR-W13-71): writing a bootstrap chunk's or a state snapshot's spill file fails and creates neither
/// `accounts/<key>/` nor `staging/spill/`, which only the store's creation makes.
@Suite(.scratchDirectory)
struct RetiredDirectorySpillTests {
    /// A bootstrap body above the spill threshold for an account whose directory left fails `unwritable` and makes
    /// nothing.
    @Test func bootstrapSpillOfARetiredAccountDirectoryFailsAndCreatesNothing() throws {
        // Arrange
        let retired = try RetiredAccount.make()
        let spill = BootstrapSpill(paths: retired.paths, threshold: .standard)
        let body = JSONBody.memory([UInt8](repeating: UInt8(ascii: " "), count: SpillThreshold.standard.bytes + 1))

        // Act
        let result = Result { () throws(BootstrapSpillFailure) in try spill.body(for: body) }

        // Assert
        #expect(throws: BootstrapSpillFailure.self) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: retired.paths.directory.path(percentEncoded: false)))
        #expect(try retired.tombstoneEntries() == ["store.sqlite"])
    }

    /// A state snapshot's spill file for an account whose directory left fails as the missing folder it met and makes
    /// nothing.
    @Test func stateSnapshotSpillOfARetiredAccountDirectoryFailsAndCreatesNothing() throws {
        // Arrange
        let retired = try RetiredAccount.make()
        let spill = StateSnapshotSpill(paths: retired.paths, intent: IntentID.random())

        // Act
        let result = Result { () throws(SpillFailure) in try spill.write([Array(#"{"type":"m.room.name"}"#.utf8)]) }

        // Assert
        #expect(throws: SpillFailure.io(NSFileNoSuchFileError)) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: retired.paths.directory.path(percentEncoded: false)))
        #expect(try retired.tombstoneEntries() == ["store.sqlite"])
    }
}

/// An account directory, holding only a store file, that the wipe moved to its tombstone `accounts/.wipe-<key>`.
private struct RetiredAccount {
    /// The account's paths.
    let paths: AccountPaths
    /// The tombstone.
    let tombstone: URL

    /// Makes the directory and retires it.
    static func make() throws -> RetiredAccount {
        let root = FabricPaths(root: try TestScratch.newFolder(named: "retired"))
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let paths = root.account(key)
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        try Data().write(to: paths.store)
        let tombstone = root.accounts.appending(path: ".wipe-" + key.rawValue, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: paths.directory, to: tombstone)
        return RetiredAccount(paths: paths, tombstone: tombstone)
    }

    /// The names in the tombstone.
    func tombstoneEntries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: tombstone.path(percentEncoded: false)).sorted()
    }
}
