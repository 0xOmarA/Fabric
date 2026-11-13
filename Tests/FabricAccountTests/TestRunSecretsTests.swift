@testable import FabricAccount
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The keychain of a test run (named without the word the unit suite skips for the opt-in keychain suite, so it runs in
/// `unit`): a test run's roles keep their secrets in the run's keychain file with the system's semantics, and a role
/// picks that file for a test run's namespace. Nothing here reaches the login keychain.
@Suite(.scratchDirectory)
struct TestRunSecretsTests {
    /// Add, read, update and delete answer as the system's do (a duplicate add replaces nothing, an update or delete of a
    /// missing item finds nothing), and a second keychain over the same root, another process of the run, reads what the
    /// first wrote.
    @Test func runFileKeepsItemsWithTheSystemsSemanticsAcrossProcessesOfTheRun() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "run-root")
        let first = RunKeychain(root: root)
        let second = RunKeychain(root: root)
        let item = KeychainNamespace.testRun("host").sealingKeyItem(try AccountKey("00112233445566778899aabbccddeeff"))
        let missing = KeychainNamespace.testRun("host").pendingLogoutItem(try AccountKey("00112233445566778899aabbccddeeff"))

        // Act
        let added = first.add(item, value: SecretBytes([1, 2, 3]))
        let duplicate = first.add(item, value: SecretBytes([9]))
        let readBySecond = Self.bytes(second.read(item))
        let updated = second.update(item, value: SecretBytes([4, 5]))
        let readAfterUpdate = Self.bytes(first.read(item))
        let updateMissing = first.update(missing, value: SecretBytes([7]))
        let deleted = first.delete(item)
        let deleteAgain = second.delete(item)
        let readAfterDelete = second.read(item)
        let file = root.appending(path: RunKeychain.fileName).path(percentEncoded: false)

        // Assert
        #expect([added, duplicate, updated, updateMissing, deleted, deleteAgain] == [.success, .duplicateItem, .success, .itemNotFound, .success, .itemNotFound])
        #expect(readBySecond == [1, 2, 3])
        #expect(readAfterUpdate == [4, 5])
        #expect(Self.status(readAfterDelete) == .itemNotFound)
        #expect(FileManager.default.fileExists(atPath: file))
        #expect(RunKeychain.fileName == "host-keychain.json")
    }

    /// A file that cannot be parsed is no empty keychain: every call answers `errSecNotAvailable`, a transient
    /// unavailability, and the file is left as it was.
    @Test func unreadableRunFileIsUnavailableNeverEmpty() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "run-root")
        let file = root.appending(path: RunKeychain.fileName)
        try Data("not json".utf8).write(to: file)
        let keychain = RunKeychain(root: root)
        let item = KeychainNamespace.testRun("host").sealingKeyItem(try AccountKey("00112233445566778899aabbccddeeff"))

        // Act
        let read = keychain.read(item)
        let added = keychain.add(item, value: SecretBytes([1]))
        let after = try String(contentsOf: file, encoding: .utf8)

        // Assert
        #expect(Self.status(read) == .notAvailable)
        #expect(added == .notAvailable)
        #expect(after == "not json")
    }

    /// A role of a test run's namespace keeps its secrets in the run's keychain file in its data root; a channel's role
    /// uses the login keychain, the tests channel's too: its prefix is not under `app.fabric.test.`, so it is never
    /// taken for a test run.
    @Test func aTestRunsRoleUsesTheRunFileAndAChannelsRoleTheLoginStore() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "run-root")
        let paths = FabricPaths(root: root)
        let item = KeychainNamespace.testRun("gui").sealingKeyItem(try AccountKey("00112233445566778899aabbccddeeff"))

        // Act
        let testRun = try ProcessKeychain.backend(for: .testRun("gui"), paths: paths, mark: .suite("gui"))
        let channels = try Channel.allCases.map { channel throws(SuiteRefusal) in
            try ProcessKeychain.backend(for: .channel(channel), paths: paths, mark: .production)
        }
        let added = testRun.add(item, value: SecretBytes([6]))
        let readThroughTheFile = Self.bytes(RunKeychain(root: root).read(item))

        // Assert
        #expect(testRun is RunKeychain)
        #expect(channels.allSatisfy { $0 is SystemKeychain })
        #expect(KeychainNamespace.testRun("gui").isTestRun)
        #expect(Channel.allCases.allSatisfy { !KeychainNamespace.channel($0).isTestRun })
        #expect(added == .success)
        #expect(readThroughTheFile == [6])
    }

    /// A test copy is never given the login keychain: asked for a channel's namespace, its role is refused, for the
    /// development channel the owner's build uses and for the release one alike.
    @Test func aTestCopyIsRefusedTheLoginStoreAndTheChannelsNames() throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "run-root"))

        // Act
        let refusals = Channel.allCases.map { channel in
            Result { () throws(SuiteRefusal) in try ProcessKeychain.backend(for: .channel(channel), paths: paths, mark: .suite("gui")) }
        }

        // Assert
        for refusal in refusals {
            #expect(throws: SuiteRefusal.channelKeychain) { try refusal.get() }
        }
    }

    /// The bytes of a read that found its item, or nil.
    private static func bytes(_ read: KeychainRead) -> [UInt8]? {
        guard case .found(let value) = read else {
            return nil
        }
        return value.withSecretBytes { $0 }
    }

    /// The status of a read that failed, or nil.
    private static func status(_ read: KeychainRead) -> KeychainStatus? {
        guard case .failed(let status) = read else {
            return nil
        }
        return status
    }
}
