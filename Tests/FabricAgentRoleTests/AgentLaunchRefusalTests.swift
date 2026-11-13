import FabricAgentRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A test copy's agent is refused, as a typed result, whenever it would run on anything but a data root and keychain
/// run of its own (`SuiteIsolation`): the launchd job of a copy's Login Items entry and an app that started it with too
/// little both arrive without them. The real app's agent reads none of it.
@Suite(.scratchDirectory)
struct AgentLaunchRefusalTests {
    /// A fake `Application Support` whose channel folders do not exist yet, the locations under it, and a folder beside it.
    static func library() throws -> (applicationSupport: URL, locations: ChannelLocations, own: URL) {
        let base = try TestScratch.newFolder(named: "library")
        let support = base.appending(path: "Application Support")
        let own = base.appending(path: "own")
        for folder in [support, own] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return (support, .under(applicationSupport: support, caches: base.appending(path: "Caches")), own)
    }

    /// The refusal of a test copy's agent started with `environment` under `locations`, or none.
    static func refusal(_ environment: [String: String], locations: ChannelLocations) throws -> SuiteRefusal? {
        let suite = try AgentRolePartsTests.bundle(named: "RefusedAgent", suite: "gui")
        do {
            _ = try AgentLaunchOptions.read(bundle: suite, environment: environment, time: ManualTimeSource().timeSource, locations: locations)
            return nil
        } catch {
            return error
        }
    }

    /// No environment and a keychain run alone are each refused for the missing data root; a data root alone for the
    /// missing keychain run.
    @Test func suiteAgentWithoutItsSettingsIsRefused() throws {
        // Arrange
        let library = try Self.library()
        let root = library.own.path(percentEncoded: false)

        // Act
        let empty = try Self.refusal([:], locations: library.locations)
        let runOnly = try Self.refusal(["FABRIC_KEYCHAIN_RUN": "run"], locations: library.locations)
        let rootOnly = try Self.refusal(["FABRIC_DATA_ROOT": root], locations: library.locations)

        // Assert
        #expect(empty == .noDataRoot)
        #expect(runOnly == .noDataRoot)
        #expect(rootOnly == .noKeychainRun)
    }

    /// The channel's real folder as the data root, missing or there, and a symbolic link to it are refused.
    @Test func suiteAgentOnTheChannelFolderIsRefused() throws {
        // Arrange
        let library = try Self.library()
        let channel = library.applicationSupport.appending(path: "Fabric Dev").path(percentEncoded: false)
        let link = library.own.appending(path: "link").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: channel)

        // Act
        let missing = try Self.refusal(["FABRIC_DATA_ROOT": channel, "FABRIC_KEYCHAIN_RUN": "run"], locations: library.locations)
        let danglingLink = try Self.refusal(["FABRIC_DATA_ROOT": link, "FABRIC_KEYCHAIN_RUN": "run"], locations: library.locations)
        try FileManager.default.createDirectory(atPath: channel, withIntermediateDirectories: true)
        let existing = try Self.refusal(["FABRIC_DATA_ROOT": channel, "FABRIC_KEYCHAIN_RUN": "run"], locations: library.locations)
        let existingLink = try Self.refusal(["FABRIC_DATA_ROOT": link, "FABRIC_KEYCHAIN_RUN": "run"], locations: library.locations)

        // Assert
        #expect(missing == .channelFolder(.development, .data))
        #expect(danglingLink == .channelFolder(.development, .data))
        #expect(existing == .channelFolder(.development, .data))
        #expect(existingLink == .channelFolder(.development, .data))
    }

    /// A test copy's agent on a data root and keychain run of its own runs there.
    @Test func suiteAgentOnItsOwnRootRunsThere() throws {
        // Arrange
        let library = try Self.library()
        let root = library.own.path(percentEncoded: false)
        let suite = try AgentRolePartsTests.bundle(named: "OwnAgent", suite: "gui")

        // Act
        let options = try AgentLaunchOptions.read(
            bundle: suite, environment: ["FABRIC_DATA_ROOT": root, "FABRIC_KEYCHAIN_RUN": "run"], time: ManualTimeSource().timeSource,
            locations: library.locations)

        // Assert
        #expect(options.root == .folder(URL(filePath: root, directoryHint: .isDirectory)))
        #expect(options.keychain == .testRun("run"))
    }
}
