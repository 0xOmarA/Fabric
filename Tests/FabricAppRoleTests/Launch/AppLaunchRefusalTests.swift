import FabricAccount
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricSearch
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A test copy of the app is refused, as a typed result, whenever it would run on anything but a data root and keychain
/// run of its own (`SuiteIsolation`): without a root, on a channel's real folder by any path, without a keychain run, or
/// with a benchmark root on a channel's folder. The real app reads none of it.
@Suite(.scratchDirectory)
struct AppLaunchRefusalTests {
    /// A fake Library whose channel folders do not exist yet, and a folder of the test's own beside it.
    struct Library {
        /// `Application Support`.
        let applicationSupport: URL
        /// A folder outside the Library folders.
        let own: URL

        /// The locations the options compare with.
        var locations: ChannelLocations {
            .under(applicationSupport: applicationSupport, caches: applicationSupport.deletingLastPathComponent().appending(path: "Caches"))
        }

        /// The development channel's data folder.
        var channelData: String { applicationSupport.appending(path: "Fabric Dev").path(percentEncoded: false) }

        /// A new Library.
        static func make() throws -> Library {
            let base = try TestScratch.newFolder(named: "library")
            let library = Library(applicationSupport: base.appending(path: "Application Support"), own: base.appending(path: "own"))
            try FileManager.default.createDirectory(at: library.applicationSupport, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: library.own, withIntermediateDirectories: true)
            return library
        }
    }

    /// A bundle folder with the given suite and build marks in its `Info.plist`.
    static func bundle(suite: String?, build: String? = nil) throws -> Bundle {
        let folder = try TestScratch.newFolder(named: "bundle").appending(path: "Fabric.app", directoryHint: .isDirectory)
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info = ["CFBundleIdentifier": "app.fabric.mac.acceptance.refusal", "CFBundlePackageType": "APPL"]
        info[AppLaunchOptions.suiteKey] = suite
        info[BundleBuildReader.key] = build
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
    }

    /// What a test copy started with `environment` and `arguments` reads under `library`: its options or its refusal.
    static func read(_ environment: [String: String], arguments: [String] = ["Fabric"], in library: Library) throws -> Result<AppLaunchOptions, SuiteRefusal> {
        let suite = try bundle(suite: "gui")
        return Result { () throws(SuiteRefusal) in
            try AppLaunchOptions.read(bundle: suite, arguments: arguments, environment: environment, benchmarks: .included, locations: library.locations)
        }
    }

    /// The refusal of `result`, or none.
    static func refusal(_ result: Result<AppLaunchOptions, SuiteRefusal>) -> SuiteRefusal? {
        guard case .failure(let refusal) = result else {
            return nil
        }
        return refusal
    }

    /// A test copy started with no environment at all (a LaunchServices launch: a notification click, a link, the
    /// Finder), or with only a keychain run, is refused for its missing data root; the real app started the same way
    /// runs on its channel.
    @Test func suiteCopyWithoutDataRootIsRefused() throws {
        // Arrange
        let library = try Library.make()

        // Act
        let empty = Self.refusal(try Self.read([:], in: library))
        let runOnly = Self.refusal(try Self.read(["FABRIC_KEYCHAIN_RUN": "run"], in: library))
        let relative = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": "relative/root", "FABRIC_KEYCHAIN_RUN": "run"], in: library))
        let production = try AppLaunchOptions.read(
            bundle: try Self.bundle(suite: nil), arguments: ["Fabric"], environment: [:], benchmarks: .included, locations: library.locations)

        // Assert
        #expect(empty == .noDataRoot)
        #expect(runOnly == .noDataRoot)
        #expect(relative == .relativeDataRoot)
        #expect(production == .production)
    }

    /// A test copy the agent started through LaunchServices with the settings its launcher passes on
    /// (`LaunchForwarding.variables`: the window-screen request and the signpost switch, never the data root) is
    /// refused, so that launcher's gap cannot put the copy on the channel's folder.
    @Test func suiteCopyStartedWithTheForwardedSettingsAloneIsRefused() throws {
        // Arrange
        let library = try Library.make()
        let full = [
            "FABRIC_DATA_ROOT": library.own.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": "run", WindowScreenRequest.variable: "builtin",
            SignpostSwitch.variable: "off",
        ]
        let forwarded = LaunchForwarding.variables(from: full)

        // Act
        let refusal = Self.refusal(try Self.read(forwarded, in: library))

        // Assert
        #expect(forwarded[WindowScreenRequest.variable] == "builtin")
        #expect(refusal == .noDataRoot)
    }

    /// A test copy whose data root is the channel's real folder, before and after that folder exists, or a symbolic
    /// link to it, is refused.
    @Test func suiteCopyOnTheChannelFolderIsRefused() throws {
        // Arrange
        let library = try Library.make()
        let link = library.own.appending(path: "link").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: library.channelData)

        // Act
        let missing = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": library.channelData, "FABRIC_KEYCHAIN_RUN": "run"], in: library))
        let danglingLink = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": link, "FABRIC_KEYCHAIN_RUN": "run"], in: library))
        try FileManager.default.createDirectory(atPath: library.channelData, withIntermediateDirectories: true)
        let existing = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": library.channelData, "FABRIC_KEYCHAIN_RUN": "run"], in: library))
        let existingLink = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": link, "FABRIC_KEYCHAIN_RUN": "run"], in: library))

        // Assert
        #expect(missing == .channelFolder(.development, .data))
        #expect(danglingLink == .channelFolder(.development, .data))
        #expect(existing == .channelFolder(.development, .data))
        #expect(existingLink == .channelFolder(.development, .data))
    }

    /// A test copy on its own data root without a keychain run, or with an empty one, is refused: it would use the
    /// channel's item names in the login keychain.
    @Test func suiteCopyWithoutItemsRunIsRefused() throws {
        // Arrange
        let library = try Library.make()
        let root = library.own.path(percentEncoded: false)

        // Act
        let none = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": root], in: library))
        let empty = Self.refusal(try Self.read(["FABRIC_DATA_ROOT": root, "FABRIC_KEYCHAIN_RUN": ""], in: library))

        // Assert
        #expect(none == .noKeychainRun)
        #expect(empty == .noKeychainRun)
    }

    /// A bench copy whose scenario root is the channel's folder is refused even on a data root of its own, because the
    /// scenario root becomes the data root.
    @Test func benchRootOnTheChannelFolderIsRefused() throws {
        // Arrange
        let library = try Library.make()
        let arguments = ["Fabric", "--perf-scenario", "app.coldLaunch", "--perf-root", library.channelData]
        let environment = ["FABRIC_DATA_ROOT": library.own.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": "run"]

        // Act
        let refusal = Self.refusal(try Self.read(environment, arguments: arguments, in: library))

        // Assert
        #expect(refusal == .channelFolder(.development, .data))
    }

    /// A test copy on a data root and keychain run of its own reads them, and nothing of the channel's.
    @Test func suiteCopyOnItsOwnRootRunsThere() throws {
        // Arrange
        let library = try Library.make()
        let root = library.own.path(percentEncoded: false)

        // Act
        let options = try Self.read(["FABRIC_DATA_ROOT": root, "FABRIC_KEYCHAIN_RUN": "run"], in: library).get()

        // Assert
        #expect(options.root == .folder(URL(filePath: root, directoryHint: .isDirectory)))
        #expect(options.keychain == .testRun("run"))
        #expect(options.namespace.prefix == "app.fabric.test.run")
    }

    /// Mistake: a choice of the earlier search that a previous build saved from its Advanced setting still applied at
    /// launch (the owner's report 7 of 2026-11-22: "Earlier search should not be an option to users"). Every launch
    /// takes the new search and drops the saved choice; the suite override still wins for a suite bundle only.
    @MainActor
    @Test func launchDropsAnEarlierSearchChoiceSavedByAPreviousBuild() throws {
        // Arrange
        let domain = try TestScratch.newDefaultsDomain(named: "search-engine")
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set(SearchEngineChoice.blindIndex.rawValue, forKey: "FabricSearchEngine")
        let library = try Library.make()
        let production = try Self.bundle(suite: nil)
        let suite = try Self.bundle(suite: "gui")
        var environment = ["FABRIC_DATA_ROOT": library.own.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": "search"]

        // Act
        let chosen = SearchEngineChoice.launchChoice(clearing: defaults)
        let left = try #require(UserDefaults(suiteName: domain)).object(forKey: "FabricSearchEngine")
        let suiteDefault = try AppLaunchOptions.read(
            bundle: suite, arguments: ["Fabric"], environment: environment, locations: library.locations, searchPreference: chosen)
        environment[SearchEngineChoice.variable] = SearchEngineChoice.blindIndex.rawValue
        let normal = try AppLaunchOptions.read(
            bundle: production, arguments: ["Fabric"], environment: environment, locations: library.locations, searchPreference: chosen)
        let overridden = try AppLaunchOptions.read(
            bundle: suite, arguments: ["Fabric"], environment: environment, locations: library.locations, searchPreference: chosen)

        // Assert
        #expect(chosen == .searchFile)
        #expect(left == nil)
        #expect(normal.searchEngine == .searchFile)
        #expect(suiteDefault.searchEngine == .searchFile)
        #expect(overridden.searchEngine == .blindIndex)
    }
}
