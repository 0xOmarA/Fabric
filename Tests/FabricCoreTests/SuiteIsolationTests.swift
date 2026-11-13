import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A test copy runs only on a data root and keychain run of its own (`SuiteIsolation`): without them, or on a root that
/// reaches a channel's real folder by any path, it is refused; the real app is never refused and never reads them.
@Suite(.scratchDirectory)
struct SuiteIsolationTests {
    /// A fake user Library: `Application Support` and `Caches` folders, with the channels' folders made only when asked.
    struct Library {
        /// `Application Support`.
        let applicationSupport: URL
        /// `Caches`.
        let caches: URL
        /// A folder of the test's own beside both, outside them.
        let own: URL

        /// The locations the check compares with.
        var locations: ChannelLocations { .under(applicationSupport: applicationSupport, caches: caches) }

        /// The development channel's data folder, `Application Support/Fabric Dev`.
        var developmentData: URL { applicationSupport.appending(path: Channel.development.dataRootName, directoryHint: .isDirectory) }

        /// A Library whose channel folders do not exist, as on the owner's Mac before he signs in.
        static func make() throws -> Library {
            let base = try TestScratch.newFolder(named: "library")
            let library = Library(
                applicationSupport: base.appending(path: "Application Support", directoryHint: .isDirectory),
                caches: base.appending(path: "Caches", directoryHint: .isDirectory), own: base.appending(path: "own", directoryHint: .isDirectory))
            for folder in [library.applicationSupport, library.caches, library.own] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            return library
        }
    }

    /// The environment of a run on `root` with a keychain run.
    static func environment(root: String) -> [String: String] {
        [SuiteIsolation.dataRootVariable: root, SuiteIsolation.keychainRunVariable: "suite-isolation"]
    }

    /// The path of `url` as the environment carries it.
    static func path(_ url: URL) -> String {
        url.path(percentEncoded: false)
    }

    /// The refusal `environment` gets under `library`, or none.
    static func refusal(_ environment: [String: String], in library: Library) -> SuiteRefusal? {
        do {
            _ = try SuiteIsolation.check(environment: environment, locations: library.locations)
            return nil
        } catch {
            return error
        }
    }

    /// A data root and keychain run of its own pass, and the check hands both back as the environment named them.
    @Test func ownRootAndRunPass() throws {
        // Arrange
        let library = try Library.make()
        let root = library.own.appending(path: "root", directoryHint: .isDirectory)

        // Act
        let isolation = try SuiteIsolation.check(environment: Self.environment(root: Self.path(root)), locations: library.locations)

        // Assert
        #expect(Self.path(isolation.root) == Self.path(root))
        #expect(isolation.keychainRun == "suite-isolation")
    }

    /// No data root, an empty one and a relative one are each refused before the keychain run is looked at.
    @Test func missingEmptyAndRelativeDataRootsAreRefused() throws {
        // Arrange
        let library = try Library.make()
        let run = [SuiteIsolation.keychainRunVariable: "suite-isolation"]

        // Act
        let none = Self.refusal(run, in: library)
        let empty = Self.refusal(run.merging([SuiteIsolation.dataRootVariable: ""]) { $1 }, in: library)
        let relative = Self.refusal(run.merging([SuiteIsolation.dataRootVariable: "relative/root"]) { $1 }, in: library)
        let nothing = Self.refusal([:], in: library)

        // Assert
        #expect(none == .noDataRoot)
        #expect(empty == .noDataRoot)
        #expect(relative == .relativeDataRoot)
        #expect(nothing == .noDataRoot)
    }

    /// A data root of its own without a keychain run, or with an empty one, is refused: the copy would use the channel's
    /// item names in the login keychain.
    @Test func missingOrEmptyItemsRunIsRefused() throws {
        // Arrange
        let library = try Library.make()
        let root = Self.path(library.own.appending(path: "root"))

        // Act
        let none = Self.refusal([SuiteIsolation.dataRootVariable: root], in: library)
        let empty = Self.refusal([SuiteIsolation.dataRootVariable: root, SuiteIsolation.keychainRunVariable: ""], in: library)

        // Assert
        #expect(none == .noKeychainRun)
        #expect(empty == .noKeychainRun)
    }

    /// The channel's data folder is refused as a data root whether or not it exists yet, spelled in another case, with a
    /// trailing slash, through `.` and `..` parts, or as a folder inside it; so are its caches folder and the release
    /// channel's folders.
    @Test func channelFoldersAreRefusedExistingOrNot() throws {
        // Arrange
        let library = try Library.make()
        let data = Self.path(library.developmentData)
        let support = Self.path(library.applicationSupport)
        let spellings = [
            data, support + "/fabric dev", support + "/FABRIC DEV/", data + "/accounts", support + "/./Fabric Dev",
            Self.path(library.own) + "/../Application Support/Fabric Dev",
        ]

        // Act
        let missing = spellings.map { Self.refusal(Self.environment(root: $0), in: library) }
        try FileManager.default.createDirectory(at: library.developmentData, withIntermediateDirectories: true)
        let existing = spellings.map { Self.refusal(Self.environment(root: $0), in: library) }
        let caches = Self.refusal(Self.environment(root: Self.path(library.caches) + "/Fabric Dev"), in: library)
        let release = Self.refusal(Self.environment(root: support + "/Fabric"), in: library)
        let tests = [support, Self.path(library.caches)].map { Self.refusal(Self.environment(root: $0 + "/" + Channel.tests.dataRootName), in: library) }

        // Assert
        #expect(missing == Array(repeating: .channelFolder(.development, .data), count: spellings.count))
        #expect(existing == Array(repeating: .channelFolder(.development, .data), count: spellings.count))
        #expect(caches == .channelFolder(.development, .caches))
        #expect(release == .channelFolder(.release, .data))
        // The tests channel's folders are no person's: only the real channels' are refused.
        #expect(tests == [nil, nil])
    }

    /// A data root that holds a channel's folder (the Library folder itself, or `/`) is refused: anything that cleans the
    /// root would take the real folder with it.
    @Test func dataRootHoldingAChannelFolderIsRefused() throws {
        // Arrange
        let library = try Library.make()

        // Act
        let support = Self.refusal(Self.environment(root: Self.path(library.applicationSupport)), in: library)
        let top = Self.refusal(Self.environment(root: "/"), in: library)

        // Assert
        #expect(support == .channelFolder(.release, .data))
        #expect(top == .channelFolder(.release, .data))
    }

    /// A data root that is a symbolic link to the channel's folder is refused: an absolute link and a relative one, to the
    /// existing folder and to the folder that does not exist yet (a dangling link, today's case on the owner's Mac), a
    /// link to the Library folder with the channel's name after it, and a chain of two links.
    @Test func symbolicLinksToTheChannelFolderAreRefused() throws {
        // Arrange
        let library = try Library.make()
        let manager = FileManager.default
        let absolute = library.own.appending(path: "absolute")
        let relative = library.own.appending(path: "relative")
        let toSupport = library.own.appending(path: "support")
        let chain = library.own.appending(path: "chain")
        try manager.createSymbolicLink(atPath: Self.path(absolute), withDestinationPath: Self.path(library.developmentData))
        try manager.createSymbolicLink(atPath: Self.path(relative), withDestinationPath: "../Application Support/Fabric Dev")
        try manager.createSymbolicLink(atPath: Self.path(toSupport), withDestinationPath: Self.path(library.applicationSupport))
        try manager.createSymbolicLink(atPath: Self.path(chain), withDestinationPath: Self.path(absolute))
        let roots = [Self.path(absolute), Self.path(relative), Self.path(toSupport) + "/Fabric Dev", Self.path(chain), Self.path(chain) + "/accounts"]

        // Act
        let dangling = roots.map { Self.refusal(Self.environment(root: $0), in: library) }
        try manager.createDirectory(at: library.developmentData, withIntermediateDirectories: true)
        let existing = roots.map { Self.refusal(Self.environment(root: $0), in: library) }

        // Assert
        #expect(dangling == Array(repeating: .channelFolder(.development, .data), count: roots.count))
        #expect(existing == Array(repeating: .channelFolder(.development, .data), count: roots.count))
    }

    /// A link that loops is refused rather than followed forever.
    @Test func loopingLinkIsRefused() throws {
        // Arrange
        let library = try Library.make()
        let first = library.own.appending(path: "first")
        let second = library.own.appending(path: "second")
        try FileManager.default.createSymbolicLink(atPath: Self.path(first), withDestinationPath: Self.path(second))
        try FileManager.default.createSymbolicLink(atPath: Self.path(second), withDestinationPath: Self.path(first))

        // Act
        let refusal = Self.refusal(Self.environment(root: Self.path(first)), in: library)

        // Assert
        #expect(refusal == .unresolvableDataRoot)
    }

    /// Under the user's real Library, the development channel's data folder is refused by its own path and by its
    /// firmlinked path on the data volume, and the release channel's caches folder by its path. The check only reads
    /// links and file identities; it creates nothing.
    @Test func realChannelFoldersAreRefusedByEveryPath() throws {
        // Arrange
        let support = try #require(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let data = Self.path(support) + "/Fabric Dev"
        let existedBefore = FileManager.default.fileExists(atPath: data)

        // Act
        let direct = Self.realRefusal(data)
        let firmlinked = Self.realRefusal("/System/Volumes/Data" + data)
        let releaseCaches = Self.realRefusal(Self.path(caches) + "/Fabric")

        // Assert
        #expect(direct == .channelFolder(.development, .data))
        #expect(firmlinked == .channelFolder(.development, .data))
        #expect(releaseCaches == .channelFolder(.release, .caches))
        #expect(FileManager.default.fileExists(atPath: data) == existedBefore)
    }

    /// A root through a channel's folder name under any `Library` is refused even when the locations compared with
    /// are elsewhere, as they are for a process started with `CFFIXED_USER_HOME`, which moves Foundation's home and the
    /// user database's answer alike; the owner's real folder path is refused that way without being touched. A folder
    /// of the same name outside a Library, or under another Library folder, passes.
    @Test func channelFolderNamesUnderAnyLibraryAreRefused() throws {
        // Arrange
        let library = try Library.make()
        let elsewhere = Self.path(library.own)
        let roots = [
            "/Users/someone/Library/Application Support/Fabric Dev", "/Users/someone/library/application support/FABRIC/accounts",
            "/Volumes/Other/Users/x/Library/Caches/Fabric Dev",
        ]
        let passing = [elsewhere + "/Fabric Dev", elsewhere + "/Library/Fabric Dev", elsewhere + "/Library/Application Support/Fabric Devs"]

        // Act
        let refused = roots.map { Self.refusal(Self.environment(root: $0), in: library) }
        let passed = passing.map { Self.refusal(Self.environment(root: $0), in: library) }

        // Assert
        #expect(refused == [.channelFolder(.development, .data), .channelFolder(.release, .data), .channelFolder(.development, .caches)])
        #expect(passed == [nil, nil, nil])
    }

    /// The refusal of `root` under the user's real Library.
    static func realRefusal(_ root: String) -> SuiteRefusal? {
        do {
            _ = try SuiteIsolation.check(environment: environment(root: root))
            return nil
        } catch {
            return error
        }
    }

    /// The real app is never refused and never reads the settings: no data root, the channel's folder itself and a
    /// keychain run all give `.production`. A test copy gets its checked root.
    @Test func productionIgnoresTheSettingsAndASuiteIsChecked() throws {
        // Arrange
        let library = try Library.make()
        let environments = [[:], Self.environment(root: Self.path(library.developmentData)), [SuiteIsolation.keychainRunVariable: "run"]]
        let own = Self.environment(root: Self.path(library.own))

        // Act
        let production = try environments.map { environment throws(SuiteRefusal) in
            try ProcessIsolation.of(mark: .production, environment: environment, locations: library.locations)
        }
        let suite = try ProcessIsolation.of(mark: .suite("gui"), environment: own, locations: library.locations)
        guard case .suite(let isolation) = suite else {
            Issue.record("a test copy on its own root was not given it: \(suite)")
            return
        }
        let refused = Result { () throws(SuiteRefusal) in try ProcessIsolation.of(mark: .suite("gui"), environment: [:], locations: library.locations) }

        // Assert
        #expect(production == Array(repeating: .production, count: environments.count))
        #expect(Self.path(isolation.root) == Self.path(library.own))
        #expect(isolation.keychainRun == "suite-isolation")
        #expect(throws: SuiteRefusal.noDataRoot) { try refused.get() }
    }

    /// A test copy carrying a real channel's bundle identifier is refused by the helper's and the probe's check; a test
    /// copy under its own identifier or the tests channel's (the system-test rigs' copies), and the real app under the
    /// channel's, pass.
    @Test func channelIdentifierIsRefusedOnlyInATestCopy() throws {
        // Arrange
        let suite = SuiteMark.suite("gui")

        // Act
        let development = Result { () throws(SuiteRefusal) in try SuiteIsolation.checkIdentity(mark: suite, bundleIdentifier: "app.fabric.mac.dev") }
        let release = Result { () throws(SuiteRefusal) in try SuiteIsolation.checkIdentity(mark: suite, bundleIdentifier: "app.fabric.mac") }

        // Assert
        #expect(throws: SuiteRefusal.channelIdentifier(.development)) { try development.get() }
        #expect(throws: SuiteRefusal.channelIdentifier(.release)) { try release.get() }
        try SuiteIsolation.checkIdentity(mark: suite, bundleIdentifier: "app.fabric.mac.acceptance.3")
        try SuiteIsolation.checkIdentity(mark: suite, bundleIdentifier: "app.fabric.mac.platformtest")
        try SuiteIsolation.checkIdentity(mark: suite, bundleIdentifier: Channel.tests.bundleIdentifier)
        try SuiteIsolation.checkIdentity(mark: .production, bundleIdentifier: "app.fabric.mac.dev")
    }

    /// The mark is a suite for any `FabricTestSuite` string and production without one.
    @Test func markFollowsTheInfoPlistValue() {
        // Arrange
        let values: [String?] = ["gui", "", nil]

        // Act
        let marks = values.map(SuiteMark.init(value:))

        // Assert
        #expect(marks == [.suite("gui"), .suite(""), .production])
    }
}
