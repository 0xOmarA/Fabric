import FabricCore
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance driver's in-app socket opens only for a test copy and only inside its data root: a bundle without
/// the suite mark, or with it but under an identifier a person runs, is refused before anything is bound, as is a
/// channel's default data root and a path outside the data root or one that climbs out of it.
@Suite(.scratchDirectory)
@MainActor
struct SuiteDriverListenerTests {
    /// A bundle without `FabricTestSuite` in its `Info.plist` gets no socket, even for a path inside its data root,
    /// and nothing is created at that path.
    @Test func aBundleWithoutTheSuiteMarkGetsNoSocket() throws {
        // Arrange
        let bundle = try Self.bundle(suite: false)
        let root = try TestScratch.newFolder(named: "root")
        let socket = root.appending(path: "driver/socket", directoryHint: .notDirectory)

        // Act
        let refusal = Self.refusal(socket: socket, root: root, bundle: bundle)

        // Assert
        #expect(refusal == .notATestCopy)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "driver").path(percentEncoded: false)))
    }

    /// A test copy is refused a socket outside its data root, the data root itself, a path that climbs out of it, and
    /// one inside an account directory, whose folders only the store and the account's own code create.
    @Test func aTestCopyGetsNoSocketOutsideItsDataRoot() throws {
        // Arrange
        let bundle = try Self.bundle(suite: true)
        let root = try TestScratch.newFolder(named: "root")
        let elsewhere = try TestScratch.newFolder(named: "elsewhere")
        let paths = [
            elsewhere.appending(path: "socket", directoryHint: .notDirectory),
            URL(filePath: root.path(percentEncoded: false) + "/../elsewhere/socket", directoryHint: .notDirectory),
            root,
            root.appending(path: "accounts/AK1/socket", directoryHint: .notDirectory),
        ]

        // Act
        let refusals = paths.map { Self.refusal(socket: $0, root: root, bundle: bundle) }

        // Assert
        #expect(refusals == [.outsideDataRoot, .outsideDataRoot, .outsideDataRoot, .outsideDataRoot])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "accounts").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appending(path: "socket").path(percentEncoded: false)))
    }

    /// A bundle that carries the suite mark but runs under the release or the development identifier, which a person
    /// runs, gets no socket: one wrong key in a plist is not enough. The tests channel's identifier is no person's: a
    /// test copy under it passes this check and meets the next (a socket outside its data root here, so nothing binds).
    @Test func aSuiteMarkUnderAPersonalIdentifierGetsNoSocket() throws {
        // Arrange
        let bundles = try Channel.real.map { try Self.bundle(suite: true, identifier: $0.bundleIdentifier) }
        let testsCopy = try Self.bundle(suite: true, identifier: Channel.tests.bundleIdentifier)
        let root = try TestScratch.newFolder(named: "root")
        let socket = root.appending(path: "driver/socket", directoryHint: .notDirectory)
        let outside = try TestScratch.newFolder(named: "elsewhere").appending(path: "socket", directoryHint: .notDirectory)

        // Act
        let refusals = bundles.map { Self.refusal(socket: socket, root: root, bundle: $0) }
        let testsRefusal = Self.refusal(socket: outside, root: root, bundle: testsCopy)

        // Assert
        #expect(refusals == [.personalIdentity, .personalIdentity])
        #expect(testsRefusal == .outsideDataRoot)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "driver").path(percentEncoded: false)))
    }

    /// A real channel's default data root, where a person's data lives, gets no socket. The path is longer than a socket
    /// address holds, so without this refusal the listener would refuse it for its length, before it creates anything.
    @Test func aChannelsDefaultDataRootGetsNoSocket() throws {
        // Arrange
        let bundle = try Self.bundle(suite: true)
        let roots = try Channel.real.map { try FabricPaths.standard(for: $0).root }
        let name = String(repeating: "s", count: SuiteDriverListener.longestSocketPath + 1)

        // Act
        let refusals = roots.map { Self.refusal(socket: $0.appending(path: name, directoryHint: .notDirectory), root: $0, bundle: bundle) }

        // Assert
        #expect(refusals == [.defaultDataRoot, .defaultDataRoot])
    }

    /// The listener's refusal for `socket` in `root` of `bundle`, or nil when it started (and is stopped again).
    static func refusal(socket: URL, root: URL, bundle: Bundle) -> SuiteDriverListener.Refusal? {
        do {
            let listener = try SuiteDriverListener.start(socket: socket, root: root, bundle: bundle)
            listener.stop()
            return nil
        } catch {
            return error
        }
    }

    /// A bundle in the scratch folder whose `Info.plist` carries the suite mark when `suite` says so.
    static func bundle(suite: Bool, identifier: String? = nil) throws -> Bundle {
        let folder = try TestScratch.newFolder(named: (identifier ?? (suite ? "Suite" : "Shipping")) + ".app")
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = [
            "CFBundleIdentifier": identifier ?? (suite ? "app.fabric.test.suite" : "app.fabric.test.shipping"), "CFBundlePackageType": "APPL",
        ]
        if suite {
            info[SuiteDriverListener.suiteKey] = "gui"
        }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
    }
}
